# Contributing to Rinse

## Reporting a bug

Open an issue with your macOS version, your Rinse version, what you did and what happened. If files are involved, describe them without sharing private names or paths.

## Making a change

1. Fork the repository and create a branch.
2. Make one focused change.
3. Run `bash build.sh 0.0.1 OWNER/REPO` on a Mac. It must finish without errors.
4. Open a pull request that says what changed and why.

## Rules for code that deletes

- Every removal goes through `canRemove`, which refuses protected folders.
- Never follow symbolic links while deleting.
- When something is uncertain, keep the file.
- Add a test to `tests/main.swift` for each new rule, including a case where nothing should be removed.
