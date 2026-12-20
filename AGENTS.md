# Notes for AI agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/STYLE.md](docs/STYLE.md) first.
They apply to you.

- Keep changes focused. Do not rewrite unrelated files or reformat the tree.
- No comments in app code, except terse codec headers. Keep files readable and
  split when a file stops fitting in your head.
- Match existing patterns before inventing a new one.
- The sandbox has no `io`, `os`, `package`, `load`, `loadstring` or
  `collectgarbage`. Do not assume desktop Lua behavior.
- Never invent `ctx` methods or signatures. The XTApp API reference is not in
  this repository; mark unverified host behavior as such.
- Stay within the host limits in [docs/HOST.md](docs/HOST.md): 1 MB heap,
  64 KB file reads, 128 KB kept response bodies, 8 runtime images.
- Write or update a test with every behavior change, then run `make check`.
- Do not commit temporary card images, captures or credentials. Keep
  `x4pro-emu` and local emulator setup outside this repository.
- New user-visible strings should be plain English for now; add a locale
  layer intentionally if localization is introduced.
