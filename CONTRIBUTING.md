# Contributing to Corc the Cyborg

Corc is a personal project. Open an issue before you write a large change.

## Before you change code

- Put logic in a package under `Packages/`, with tests. The app target stays thin.
- Write a test that fails without your change, and passes with it.
- Corc does not read, copy or store the CLIs' credentials. Keep it that way.
- Corc signals only processes that it started and recorded.
- Every automatic step needs a manual way to stop it and recover.

## Before you send it

1. Run `swift test` in each package you changed.
2. Run `./Scripts/gate.sh` for a change that touches more than one package.
3. Build the app ([README](README.md)).
4. Say what you ran and what happened. Say what you did not run.

Keep one topic per pull request. Add a screenshot when the interface changes.

## Sensitive material

Use synthetic fixtures. Never commit keys, tokens, cookies, account homes, shell environments, private repositories, user
names, home-folder paths, transcripts, databases, signing assets or diagnostics that are not redacted. Report a security
problem as [SECURITY.md](SECURITY.md) says.

## License

You agree that your contribution is under the [MIT License](LICENSE).
