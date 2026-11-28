# agent-shell-mermaid

Render fenced ```` ```mermaid ```` diagrams inline in [`agent-shell`](https://github.com/xenodium/agent-shell) buffers using its `agent-shell-markdown-render-functions` hook.

## Features

- **Fast, DOM-free SVG via [Pele](https://github.com/obsidianmd/pele)** (Obsidian's Mermaid renderer) or [`pelers`](https://github.com/farhnkrnapratma/pelers), with fallback support for `@mermaid-js/mermaid-cli` (`mmdc`).
- **Theme-aware** — inlines Pele's CSS variables from your active Emacs theme faces (`default`, `shadow`, `org-block`, `mode-line-inactive`, `vertical-border`, `link`) so SVGs render cleanly in `librsvg` in both light and dark themes.
- **Async + disk-cached** — uncached diagrams render asynchronously so Emacs never blocks during streaming; repeats load instantly from disk.
- **Source-preserving** — keeps the original Markdown fences under the image so copying (`agent-shell-copy-as-markdown`), saving, and toggling source (`s`) round-trip cleanly.
- **Native image controls** — `RET` / click opens the diagram, `+` / `-` / `0` resizes via `agent-shell`, `s` toggles between diagram and Mermaid source.
- **Graceful fallback** — invalid Mermaid syntax falls back to a normal syntax-highlighted code block.

## Requirements

- Emacs 29.1+ built with SVG support (for `pele`/`pelers`) or PNG support (for `mmdc`)
- [`agent-shell`](https://github.com/xenodium/agent-shell) 0.63+ (provides `agent-shell-markdown-render-functions`)
- One of:
  - [`pele`](https://github.com/obsidianmd/pele) CLI (reads Mermaid from stdin, writes SVG to stdout)
  - [`pelers`](https://github.com/farhnkrnapratma/pelers) CLI
  - [`mmdc`](https://github.com/mermaid-js/mermaid-cli) (`@mermaid-js/mermaid-cli`, outputs HiDPI PNG)

## Installation

### Doom Emacs

In `packages.el`:

```elisp
(package! agent-shell-mermaid
  :recipe (:host github
           :repo "regadas/agent-shell-mermaid.el"))
```

In `config.el`:

```elisp
(use-package! agent-shell-mermaid
  :after agent-shell
  :hook ((agent-shell-mode . agent-shell-mermaid-mode)
         (doom-load-theme . agent-shell-mermaid-on-theme-change)))
```

### `use-package` (`:vc`, Emacs 30+)

```elisp
(use-package agent-shell-mermaid
  :vc (:url "https://github.com/regadas/agent-shell-mermaid.el" :rev :newest)
  :after agent-shell
  :hook (agent-shell-mode . agent-shell-mermaid-mode)
  :config
  (add-hook 'enable-theme-functions #'agent-shell-mermaid-on-theme-change))
```

## Keybindings & Commands

On a rendered diagram:

| Key | Action |
|-----|--------|
| `RET` / `mouse-1` | Open the rendered image file |
| `s` | Toggle between rendered diagram and raw Mermaid source |
| `+` / `-` / `0` | Resize inline image (native `agent-shell` bindings) |

Interactive commands:

- `M-x agent-shell-mermaid-mode` — buffer-local minor mode
- `M-x agent-shell-mermaid-toggle-source` — toggle diagram / source at point
- `M-x agent-shell-mermaid-refresh` — re-render diagrams for the active theme (`C-u` bypasses cache)
- `M-x agent-shell-mermaid-clear-cache` — delete cached images

## Customization

| Variable | Default | Description |
|----------|---------|-------------|
| `agent-shell-mermaid-backend` | `'auto` | `'auto` (`pele` → `pelers` → `mmdc`), `'pele`, `'pelers`, or `'mmdc` |
| `agent-shell-mermaid-pele-program` | `"pele"` | Path/name of the `pele` executable |
| `agent-shell-mermaid-pelers-program` | `"pelers"` | Path/name of the `pelers` executable |
| `agent-shell-mermaid-mmdc-program` | `"mmdc"` | Path/name of the `mmdc` executable |
| `agent-shell-mermaid-mmdc-scale` | `2` | PNG scale factor passed to `mmdc -s` |
| `agent-shell-mermaid-mmdc-extra-args` | `nil` | Extra CLI arguments for `mmdc` (e.g. `("-p" "puppeteer.json")`) |
| `agent-shell-mermaid-async` | `t` | Render uncached diagrams asynchronously |
| `agent-shell-mermaid-cache-directory` | `nil` | Custom cache directory (defaults to temp dir) |
| `agent-shell-mermaid-fence-languages` | `'("mermaid")` | Fence language tags to render |
| `agent-shell-mermaid-pele-theme` | `nil` | Alist of `--pele-*` CSS variable overrides merged over Emacs theme faces |
| `agent-shell-mermaid-pele-css` | `nil` | Extra CSS rules injected as `<style>` in Pele SVGs (e.g. per-shape colors) |

### Customizing Pele colors

By default, Pele structural diagrams inherit neutral colors from your active Emacs theme faces. To override any [Pele theme variable](https://pele.run/theming) (surfaces, borders, lines, accents, or `--pele-series-1`..`8`):

```elisp
(setq agent-shell-mermaid-pele-theme
      '(("--pele-surface"     . "#edf2ff")
        ("--pele-surface-alt" . "#e0e7ff")
        ("--pele-border"      . "#5b7bd5")
        ("--pele-accent"      . "#3548cf")))
```

To color different flowchart shapes automatically (while still letting explicit Mermaid `classDef`/`style` directives override them):

```elisp
(setq agent-shell-mermaid-pele-css
      ".pele-shape-stadium rect, .pele-shape-stadium path { fill: #dbeafe; stroke: #2563eb; }
.pele-shape-stadium text { fill: #1e3a8a; }
.pele-shape-diam polygon, .pele-shape-diam path { fill: #fef3c7; stroke: #d97706; }
.pele-shape-diam text { fill: #78350f; }
.pele-shape-cyl path, .pele-shape-cyl rect { fill: #e0e7ff; stroke: #4338ca; }
.pele-shape-cyl text { fill: #312e81; }
.pele-shape-circle circle { fill: #dcfce7; stroke: #16a34a; }
.pele-shape-circle text { fill: #14532d; }")
```

Run `M-x agent-shell-mermaid-refresh` to re-render existing diagrams in the current buffer.

## License

GPL-3.0. See [LICENSE](LICENSE).
