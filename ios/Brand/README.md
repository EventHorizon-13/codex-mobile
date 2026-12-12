# Prism · 蓝紫叠窗

The owner chose **B / Prism** from [three directions](Concepts.svg). The tilted azure plane, violet front pane and terminal prompt are original geometry. This is an independent client, not an official OpenAI product.

- [Selected vector](05-prism.svg) • [layered source](Prism.icon/) • [compatibility images](../Assets.xcassets/AppIcon.appiconset/)
- [Fold](04-fold.svg) and [Orbit](06-orbit.svg) are alternatives. The numbered 01–03 files are earlier studies, not the chosen identity.
- The Xcode target uses the AppIcon single-size iOS asset catalog, with opaque 1024px RGB default, dark and monochrome tinted inputs. There is **no** rounded home-screen mask baked into these files. Separate LaunchMark and TerminalMark image sets are provided for 1×/2×/3×, light and dark.
- Prism.icon contains the editable SVG sources and a draft layer manifest. Keep the asset catalog as the build input until the layered source has been opened, validated and exported in Apple Icon Composer. Do not add a second asset called AppIcon to the same target.
- Apple platform checks still required: open the layered project in Icon Composer, inspect shadows, legibility and Clear/Mono variants, validate with actool and Xcode 26, compare Home Screen, Settings, Spotlight, launch screen and About on iPhone/iPad including iOS 16 fallback. No claim of device or native glass-icon verification is made here.

用户已选择 **B · Prism 蓝紫叠窗**。工程当前接入传统图标集，包括默认、深色和系统着色输入；启动页和应用内使用同一终端标志。分层源稿已随附，尚未在 Apple Icon Composer 或真机上验证分层清透效果和系统兼容性。
