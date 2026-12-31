# HTTPS Universal Links & IndieAuth Setup

[Micropub CMS](https://github.com/luther-io/micropub-cms) requires IndieAuth `client_id` and `redirect_uri` to be `http(s)://` URLs with the **same origin** (no custom URL schemes).

Micropub Studio supports two callback modes:
1. **Local Loopback (`127.0.0.1`)** — default; works immediately with live and local servers without hosting any files or provisioning Associated Domains.
2. **HTTPS Universal Link** — recommended for production branding so your server's consent screen and Active Tokens list display your real app domain instead of `127.0.0.1`.

---

## 1. Host the Apple App Site Association (AASA) File

On a domain you control (for example, `https://studio.example.com`), serve the following JSON at:

```
https://studio.example.com/.well-known/apple-app-site-association
```

with `Content-Type: application/json` (no redirects):

```json
{
  "applinks": {
    "details": [
      {
        "appIDs": [
          "<TEAM_ID>.io.luther.mpcms-studio"
        ],
        "components": [
          {
            "/": "/callback",
            "comment": "IndieAuth OAuth callback"
          }
        ]
      }
    ]
  },
  "webcredentials": {
    "apps": [
      "<TEAM_ID>.io.luther.mpcms-studio"
    ]
  }
}
```

Replace `<TEAM_ID>` with your 10-character Apple Developer Team ID.

---

## 2. Host IndieAuth Client Information (Recommended)

Serve a small HTML page (or IndieAuth JSON client metadata document) at your `client_id` URL, e.g. `https://studio.example.com/`:

```html
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <title>Micropub Studio</title>
  </head>
  <body class="h-app">
    <a class="u-url p-name" href="https://studio.example.com/">Micropub Studio</a>
  </body>
</html>
```

And return a simple fallback page at `/callback` in case a user opens the URL outside the app.

---

## 3. Enable Entitlements in Xcode

In `MicropubStudio.xcodeproj`, select the `MicropubStudio` target → **Signing & Capabilities**:

1. Set your **Development Team** on both `MicropubStudio` and `MicropubStudioShare` (or configure `DEVELOPMENT_TEAM` in the gitignored `Apps/Config/LocalSigning.xcconfig`).
2. Add **Associated Domains** on `MicropubStudio`:
   - `applinks:studio.example.com`
3. Verify **App Groups** (already configured in entitlements for both targets):
   - `group.io.luther.mpcms-studio`
4. Verify **Keychain Sharing** (already configured in entitlements for both targets):
   - `io.luther.mpcms-studio.shared`

---

## 4. Switch Callback Mode in Micropub Studio

Open **Settings → Advanced Setup** (or **Advanced Setup…** on the Sign-In screen):

- **Callback Mode**: `HTTPS Universal Link`
- **Client ID**: `https://studio.example.com/`
- **Redirect URI**: `https://studio.example.com/callback`

`ASWebAuthenticationSession` will now handle the HTTPS callback natively on both iOS 27 and macOS 27 without starting a local loopback listener.
