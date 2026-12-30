# Contributing to Canopy Audio

Thanks for trying Canopy Audio. Feedback from real boxes in real rooms is what decides what gets built next.

## Ways to help

- **Tell us where you run it.** Post your setup (hardware, OS, what kind of space) in [Discussions → Show and tell](https://github.com/dijon-tech/canopyaudio/discussions). It shows what hardware works and what people need.
- **Suggest features** with the [feature request form](https://github.com/dijon-tech/canopyaudio/issues/new?template=feature_request.yml), or vote on existing ones with a 👍 reaction. Reactions are how requests are ranked.
- **Report bugs** with the [bug report form](https://github.com/dijon-tech/canopyaudio/issues/new?template=bug_report.yml). Include your version and logs, and never paste passwords, streaming logins or cookies files.
- **Ask questions** in [Discussions → Q&A](https://github.com/dijon-tech/canopyaudio/discussions/categories/q-a), so the answer helps the next person too.
- **Star the repo** if Canopy Audio is useful to you. It helps other people find it.

## Code changes

The whole product is one file, `install-canopy.sh`. Before opening a pull request:

```
pip install flask requests waitress pillow mutagen pytest
pytest
bash -n install-canopy.sh
shellcheck -S error install-canopy.sh
```

For anything bigger than a small fix, open an issue or discussion first so we can agree on the approach.

Canopy Audio is source-available under the [Canopy Audio License](LICENSE), not an open-source license. By submitting a pull request, you agree that DijonTech may include your change in Canopy Audio and distribute it under that license.

## Conduct

Be kind and assume good intent. See the [Code of Conduct](CODE_OF_CONDUCT.md).
