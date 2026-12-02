// The generated module is optional. Keep the native application usable on
// installs with no bundle and when a proxy stalls while serving static assets.
export async function loadGlass() {
  let timer;
  try {
    const module = await Promise.race([
      import('/vendor/glisse-ui.min.js').catch(() => null),
      new Promise(resolve => { timer = setTimeout(resolve, 1500, null); }),
    ]);
    return module?.initializeGlass() ?? null;
  } finally {
    clearTimeout(timer);
  }
}
