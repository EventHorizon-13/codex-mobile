//! Model discovery is a deliberate, read-only request to the configured
//! provider. A returned list does not imply tool or reasoning compatibility.
use reqwest::{header::HeaderMap, Client, Url};
use serde_json::{json, Value};
use std::{collections::BTreeSet, time::Duration};
type Result<T> = std::result::Result<T, &'static str>;

pub(crate) fn list(params: &Value) -> Result<Value> {
    if params["confirmed"] != true {
        return Err("provider_confirmation_required");
    }
    let id = params["id"].as_str().ok_or("provider_required")?;
    let (url, headers) = crate::settings::provider_target(id)?;
    if url.scheme() != "https"
        || url.query().is_some()
        || url.fragment().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || !url.path().ends_with("/models")
    {
        return Err("invalid_provider_url");
    }
    // This handler runs only on the blocking RPC pool. Do not block the
    // transport actor, which must keep relaying approvals during a probe.
    tokio::runtime::Handle::current().block_on(fetch(url, headers))
}
async fn fetch(url: Url, headers: HeaderMap) -> Result<Value> {
    let client = Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .retry(reqwest::retry::never())
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(12))
        .build()
        .map_err(|_| "provider_unavailable")?;
    let mut response = client
        .get(url)
        .headers(headers)
        .send()
        .await
        .map_err(|_| "provider_unavailable")?;
    match response.status().as_u16() {
        200 => {}
        401 | 403 => return Err("provider_credentials_rejected"),
        429 => return Err("provider_rate_limited"),
        _ => return Err("provider_unavailable"),
    }
    let mut body = vec![];
    while let Some(part) = response.chunk().await.map_err(|_| "provider_unavailable")? {
        if part.len() + body.len() > 512 * 1024 {
            return Err("provider_response_too_large");
        }
        body.extend_from_slice(&part);
    }
    let parsed: Value = serde_json::from_slice(&body).map_err(|_| "invalid_model_catalog")?;
    let items = parsed["data"].as_array().ok_or("invalid_model_catalog")?;
    let mut models = BTreeSet::new();
    for item in items {
        let id = item["id"]
            .as_str()
            .filter(|id| {
                !id.is_empty()
                    && id.len() <= 256
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-._/:@+".contains(&b))
            })
            .ok_or("invalid_model_identifier")?;
        models.insert(id);
        if models.len() > 2048 {
            return Err("provider_too_many_models");
        }
    }
    Ok(json!({"models":models}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{response::Redirect, routing::get, Router};
    use tokio::net::TcpListener;
    #[tokio::test]
    async fn discovery_filters_metadata_and_never_follows_redirects() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = Url::parse(&format!("http://{}/", listener.local_addr().unwrap())).unwrap();
        let routes=Router::new()
            .route("/models",get(||async{r#"{"data":[{"id":"vendor/abc","secret":"ignored"},{"id":"vendor/abc"},{"id":"xyz"}]}"#}))
            .route("/redirect",get(||async{Redirect::temporary("/models")}))
            .route("/auth",get(||async{(axum::http::StatusCode::FORBIDDEN,"sensitive")}));
        tokio::spawn(async move { axum::serve(listener, routes).await.unwrap() });
        assert_eq!(
            fetch(base.join("models").unwrap(), HeaderMap::new())
                .await
                .unwrap(),
            json!({"models":["vendor/abc","xyz"]})
        );
        assert_eq!(
            fetch(base.join("redirect").unwrap(), HeaderMap::new()).await,
            Err("provider_unavailable")
        );
        assert_eq!(
            fetch(base.join("auth").unwrap(), HeaderMap::new()).await,
            Err("provider_credentials_rejected")
        );
        assert_eq!(
            list(&json!({"id":"example"})),
            Err("provider_confirmation_required")
        );
    }
}
