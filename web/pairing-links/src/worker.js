// Plozz pairing links Worker.
//
// Serves pairing, tracker authentication, and community shortcuts (see wrangler.toml routes):
//   1. /.well-known/apple-app-site-association
//        The Apple App Site Association (AASA) file that lets iOS treat
//        https://plozz.app/pair as a Universal Link into the Plozz app.
//   2. /pair
//        The Universal Link target. When Plozz is INSTALLED, iOS intercepts the
//        link before this page ever loads and opens the app straight into the
//        "Set up another device" flow (the pairing payload rides in the URL
//        fragment, so it never reaches this server). When Plozz is NOT installed,
//        Safari loads this page, which explains how to get Plozz and finish setup.
//
// Everything else on plozz.app is still served by the existing `plozz-website`
// Cloudflare Worker — this Worker claims only the listed routes.

const APP_ID = "N8Z5T4AK3X.com.thatcube.Plozz";

const APP_STORE_URL = "https://apps.apple.com/app/plozz-player/id6782668147";
const SHORTLINKS = [
  { path: "/discord", target: "https://discord.gg/34tvRebP5Q" },
  { path: "/github", target: "https://github.com/brandomoore/Plozz" },
];

const AASA = {
  webcredentials: { apps: [APP_ID] },
  applinks: {
    apps: [],
    details: [
      {
        appID: APP_ID,
        appIDs: [APP_ID],
        paths: ["/pair", "/pair/*"],
        components: [{ "/": "/pair" }, { "/": "/pair/*" }],
      },
    ],
  },
};

export default {
  async fetch(request) {
    const url = new URL(request.url);

    const shortcut = SHORTLINKS.find(({ path }) => url.pathname === path || url.pathname === `${path}/`);
    if (shortcut) {
      return new Response(null, {
        status: 302,
        headers: {
          location: shortcut.target,
          "cache-control": "no-store",
          "referrer-policy": "no-referrer",
        },
      });
    }

    if (url.pathname === "/.well-known/apple-app-site-association") {
      return new Response(JSON.stringify(AASA), {
        headers: {
          "content-type": "application/json",
          "cache-control": "public, max-age=3600",
        },
      });
    }

    if (url.pathname === "/pair") {
      return new Response(pairPage(), {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
        },
      });
    }

    const tracker = {
      "/auth/trakt/callback": "Trakt",
      "/auth/wetrakr/callback": "WeTrakr",
      "/auth/mdblist/callback": "MDBList",
    }[url.pathname];
    if (tracker) {
      // ASWebAuthenticationSession intercepts this navigation on a verified app.
      // Never echo, persist or exchange the authorization code on the server.
      return new Response(
        `Return to Plozz to finish connecting ${tracker}. If Plozz did not receive the sign-in, cancel and start Connect ${tracker} again in the app.`,
        {
          headers: {
            "content-type": "text/plain; charset=utf-8",
            "cache-control": "no-store",
            "referrer-policy": "no-referrer",
            "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
            "x-content-type-options": "nosniff",
          },
        },
      );
    }

    // The wildcards also catch similarly prefixed pages; keep those on the website.
    if (url.pathname.startsWith("/auth/mdblist/callback") ||
        SHORTLINKS.some(({ path }) => url.pathname.startsWith(path))) {
      return fetch(request);
    }

    // Should not happen given the routes, but fall through gracefully.
    return new Response("Not found", { status: 404 });
  },
};

function pairPage() {
  const cta = `<a class="btn" href="${APP_STORE_URL}">Download on the App Store</a>`;

  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="dark light">
<link rel="icon" href="/plozz-wordmark.svg" type="image/svg+xml">
<title>Set up Plozz</title>
<style>
  :root { color-scheme: dark light; }
  * { box-sizing: border-box; }
  body {
    margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
    font: 16px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
    background: radial-gradient(120% 120% at 50% 0%, #1c2140 0%, #0b0d18 60%, #05060c 100%);
    color: #f2f3f8; padding: 32px;
  }
  .card {
    max-width: 420px; width: 100%; text-align: center;
    background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.08);
    border-radius: 24px; padding: 40px 28px; backdrop-filter: blur(20px);
  }
  .logo {
    display: block; width: 136px; max-width: 100%; height: auto; margin: 0 auto 20px;
  }
  h1 { font-size: 24px; margin: 0 0 10px; letter-spacing: -0.02em; }
  p { margin: 0 0 14px; color: #c6c9da; }
  .soon { color: #ffd479; font-weight: 600; }
  .hint { margin-top: 10px; font-size: 13px; color: #9a9fb5; }
  .btn {
    display: inline-block; margin-top: 12px; padding: 14px 26px; border-radius: 14px;
    background: #fff; color: #0b0d18; font-weight: 700; text-decoration: none;
  }
  ol { text-align: left; margin: 20px auto 0; max-width: 320px; color: #c6c9da; padding-left: 22px; }
  li { margin-bottom: 8px; }
  .foot { margin-top: 26px; font-size: 13px; color: #7f849c; }
</style>
</head>
<body>
  <main class="card">
    <img class="logo" src="/plozz-wordmark.svg" width="896" height="464" alt="">
    <h1>Finish setting up Plozz</h1>
    <p>You scanned a Plozz pairing code. Open this link on a device that already
       has <strong>Plozz</strong> installed to sign it in automatically.</p>
    ${cta}
    <ol>
      <li>Install Plozz on the device you’re setting up (if it isn’t already).</li>
      <li>Open Plozz and choose <strong>“Set up from another device.”</strong></li>
      <li>On a device that’s already signed in, scan the code shown — everything
          transfers privately over your local network.</li>
    </ol>
    <p class="foot">Your pairing details are never sent to this page — they stay
       on your devices, end-to-end encrypted.</p>
  </main>
</body>
</html>`;
}
