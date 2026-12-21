# Developer onboarding deck

[`slides.md`](slides.md) is a [Marp](https://marp.app/) slide deck introducing
ExitOS architecture, repository layout, development workflow, and release
process. Keep it in sync when [architecture.md](../architecture.md),
[build.md](../build.md), or [roadmap.md](../roadmap.md) change.

On GitHub, `slides.md` renders as plain Markdown. To preview or export it with
[Nix](https://nixos.org/download/):

Open the presenter preview:

```sh
nix run nixpkgs#marp-cli -- --preview docs/intro/slides.md
```

Export standalone HTML:

```sh
nix run nixpkgs#marp-cli -- docs/intro/slides.md -o slides.html
```

Export PDF (requires Chrome):

```sh
nix run nixpkgs#marp-cli -- docs/intro/slides.md --pdf
```

You can also preview and export `slides.md` with the Marp extension for VS Code.
