# build.io

Builds Overdesk's release packages (Linux, Windows, macOS) from a release tag.

To run: Actions › Build › Run workflow, with the tag (for example `v0.3.8`).

Output: one workflow artifact, `overdesk-<tag>`, with the signed packages, their signatures, `latest.json` and `SHA256SUMS`. Nothing is published from here.
