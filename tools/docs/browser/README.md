# tools/docs/browser: the scripts a docs site runs in the browser

Small modules, and the only TypeScript of the docs tools: everything that runs at build time (rendering, layout, checks) is Zig,
and these run in the reader's browser, where a Zig tool does not. Each is a progressive enhancement: a page reads the same without it.

| module | what it does |
|---|---|
| `copy.js` (`src/copy.ts`) | Adds a `<button class="copy">Copy</button>` to each code block, the `<pre><code>` docsite renders. A click puts the text of the block on the clipboard and the button says `Copied`, or `Press Ctrl+C` when the browser refuses the write, until the next click. A browser without the clipboard API gets no button. |
| `docs-menu.js` (`src/docs-menu.ts`) | The docs menu, `<details class="docs-menu">`, is open in the markup. Below 60rem (`matchMedia('(min-width: 60rem)')` does not match) the script closes it, and opens it again when the window grows to 60rem or more. A browser without `matchMedia` keeps it open. docsite's pages do not have the menu yet: the script is for the page layout that adds it. |

None has tabs or does anything on scroll. None makes markup from a string, runs a string as code or makes a request, so each
passes the script scan of `docsite check-dist` (`script-api`, `tools/docs/docsite/src/check_js.zig`), which refuses those words in
any script of a site. The button and the menu carry no style of their own; the site's style sheet places them by their class.

A site loads each as a module from its `assets/` (`<script type="module" src="/assets/<hash>/copy.js">`), which the site's
Content-Security-Policy allows as a script of its own origin.

## Build and test

Everything runs on the farm through buildrules' Node rules (`rules/node`), from the npm packages pinned by hash: no `npm install`,
no network, no host Node.

```sh
buck2 build //tools/docs/browser:typecheck   # tsc --noEmit over src/ and test/
buck2 build //tools/docs/browser:test        # jest in jsdom, with coverage of src/
buck2 build //tools/docs/browser:scripts     # tsc: the directory of copy.js and docs-menu.js
```

`//tools/docs/browser:coverage_floor` holds the lines and branches of `src/` that the tests reach to `coverage_floor.txt`.
`//tools/docs/docsite:check_dist_unit` takes the compiled modules of `:scripts` and holds them to check-dist: the clean site with them
is refused nothing, and the same with an `eval` or a `fetch` call added to one of them is refused `script-api` at that line.

The tests (`test/*.test.ts`) run each module once per test on a page they write, in jsdom, with a clipboard or a `matchMedia` of
their own, since jsdom has neither.

## Pins

`package.json` names the development packages at exact versions: `typescript` (the tsc that compiles the modules), `jest`,
`ts-jest`, `@types/jest` and `jest-environment-jsdom` (which brings jsdom). `package-lock.json` holds every package of their closure
with its integrity hash, and `pins.lock.bzl` holds each tarball's URL, sha512, sha256 and size, which `npm_modules` fetches and
checks. The pins are made the way `infra/site` makes its own (`infra/site/pins.toml`): `pins.toml` lists nothing, since the package pins only
npm tarballs; after a change to `package.json`, `npm install --package-lock-only --ignore-scripts` writes `package-lock.json`, and
`./buck2 run buildrules//rules/kpin -- update --pins pins.toml --lock pins.lock.bzl --npm package-lock.json`, run in this directory,
fetches what the lock lacks and writes `pins.lock.bzl`. Neither step runs in a build.

## In a release

Each release ships the compiled modules as `buildrules-docs-browser-<version>-copy.js` and
`buildrules-docs-browser-<version>-docs-menu.js`, the same bytes for every platform, and the pins file of the docs tools pins each by
its sha256 and size (RELEASING.md, "The docs tools").
