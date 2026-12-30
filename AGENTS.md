# Project SOP (mandatory)

1. **Never open a pull request until the change has been tested locally and is
   stable enough.** Run the relevant local tests, build the affected image, and
   test on real hardware (including a soak/stability check) when behavior needs
   it. CI alone is not sufficient. If a PR was opened prematurely, close it and
   keep testing locally until it is stable.
2. **Never publish or promote a production release directly.** Every release
   is built and validated first as a TEST prerelease (`build-and-release.yml`).
   Run `promote-release.yml` only when the user explicitly says to publish that
   validated TEST release as the production release. A green build, CI, or
   successful hardware test is not permission by itself.

See `CONTRIBUTING.md` and `Docs/RELEASING_FIRMWARE.md` for details.
