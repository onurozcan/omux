# omux.app

This directory contains the static homepage, changelog, comparison pages and app update feed. No build step is required.

- `index.html`, `home.css` and `home.js` form the homepage. The picture tour and the enlarged viewer both use the current app captures. The SSH example simulates sleep and reconnection locally.
- `demo.css` and `demo.js` power the interactive window, in the look of the app's dark appearance. Its projects, sessions and answers are fictional. Messages, decisions, tasks and notes stay in memory until reset or reload. The demo never runs commands, calls a provider or changes a real project, and says so when you write to an agent. Claude and OpenAI marks come from `Resources/icons/` under the terms described in `Resources/icons/LICENSE.md`.
- `main.js` is shared with the other pages. It requests the latest GitHub release, prefers a DMG and falls back to a ZIP. If the request fails or scripts are disabled, download links open GitHub Releases. It also reports download and GitHub clicks to the existing Google Analytics tag. The homepage loads that tag only on omux.app and www.omux.app.
- `style.css` styles the changelog and comparison pages. Homepage styles are separate.
- `shots/` holds the product screenshots. `omux-social.jpg` is the 1200 × 630 Open Graph and Twitter card. `_redirects` keeps the previous image URLs working. `favicon.svg` and `apple-touch-icon.png` use the omux app icon.
- `_headers` sets the Cloudflare Pages response headers. `appcast.xml` is the desktop app’s update feed.

## Check the homepage

The terminal installer below the headline shares its [shell script](install) with the npm package. The static URL `/install` serves the script and the homepage link `#install` jumps to the installation guide. Follow the [release instructions](../docs/building.md#terminal-installers) when the app version changes. Check that each Copy button copies only the selected command, without the prompt sign.

Open `site/index.html` in a browser or run `python3 -m http.server 8000 --bind 127.0.0.1 --directory site` from the repository root and visit `http://127.0.0.1:8000/`. The homepage resolves local comparison and changelog links to their HTML files. Cloudflare Pages serves the extensionless production URLs.

Check the page at desktop, tablet and phone widths. In the demo, send the prepared message and use the switch it adds in the Browser, answer Billing tests from the session and from Home, go back to before a message and undo it, commit, ask for a review and send what it finds, start a task, open two sessions side by side and go to a session with ⌘K. Check the session list on a phone, keyboard navigation, reset, the picture viewer and the page without scripts. When a release changes the installation requirements, check the static version fallback and the public feature copy against the release notes.

Below the demo, cancel or allow the billing command and check that the same decision appears in the session. Inspect both branches and follow each link to the corresponding diff. Simulate sleep, reconnect and replay the example.

## Regenerate the social card

Open `scripts/social-card.html` to preview the design. It loads the homepage stylesheet and omux SVG logo, with CSS for the windows and Canvas for the light trails. It uses no generated artwork or network resources.

Run `./scripts/build-social.sh` from the repository root on macOS with Google Chrome installed. Set `CHROME` to use another Chromium executable. The script renders at double resolution and exports `site/omux-social.jpg` with `sips`. An optional output path lets you preview a change before replacing the published file. The static site serves the checked-in JPEG.

When updating the card, bump the image URL version and keep the dimensions and alternative text in sync across `index.html`, `scripts/build-pages.py` and `scripts/build-changelog.py`. Check the generated pages before publishing.

## Deploy to Cloudflare Pages

Once, create the project (pick the account when asked; the production branch name doesn't matter for direct uploads):

```sh
npx wrangler login
npx wrangler pages project create omux
```

Then, for every deploy, from the repo root:

```sh
npx wrangler pages deploy site --project-name omux
```

Wrangler prints the deployment URL (`https://<hash>.omux.pages.dev` and `https://omux.pages.dev` for production).

### Custom domain: omux.app

In the Cloudflare dashboard: **Workers & Pages › omux › Custom domains › Set up a custom domain**, enter `omux.app`, and add `www.omux.app` the same way if you want it (Pages redirects `www` to the apex only if you add a redirect; the simplest is to add both as custom domains).

While the domain is registered elsewhere and its DNS is not on Cloudflare, the dashboard shows the records to create at the current DNS provider:

- `www.omux.app`: `CNAME` to `omux.pages.dev`.
- `omux.app` (the apex): most DNS providers don't allow a CNAME at the apex. Use `ALIAS`/`ANAME`/CNAME-flattening if the provider supports it, pointing at `omux.pages.dev`; otherwise move the DNS to Cloudflare first (next paragraph). Cloudflare also asks for a `TXT` verification record for a domain that isn't on its DNS; copy it as shown.

Once the domain moves to Cloudflare (add the site to the Cloudflare account, change the nameservers at the registrar, or transfer the registration), delete those manual records: adding the custom domain in the Pages dashboard then creates the right proxied `CNAME` records automatically, and the apex works without a workaround.

Certificates are issued by Cloudflare once the records resolve; it usually takes a few minutes.

## Updating the product screenshots

The feature tour and the comparison pages use captures of a sample workspace in the current app, 1240 × 775 points. Each picture is there twice: `name.webp` at 1240 pixels and `name@2x.webp` at 2480. The page without scripts and the repository README use `chat`.

| Image in `site/shots/` | Capture |
| --- | --- |
| `chat` | A conversation with its changes beside it |
| `home` | Home with a question, a command to allow, tasks and notes |
| `panes` | Two sessions side by side with one message box |
| `review` | Changes with what the other agent found |
| `files` | A Markdown file as a page |
| `browser` | A local page beside the conversation |
| `question` | A question with its choices above the message box |

Capture only sample content. Check for account names, paths and unrelated windows before copying a new shot into the site. Update the matching alternative text and filename in `index.html`, `home.js` and `scripts/build-pages.py`, and run that script. When a filename goes, add its old address to `_redirects`. Images are cached for a week, so use new filenames for immediate changes.
