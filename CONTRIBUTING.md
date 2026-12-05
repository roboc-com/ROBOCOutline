# Contributing to ROBOC Outline

English · [日本語](CONTRIBUTING.ja.md)

The maintainer decides which pull requests to merge and which changes to ship in official releases. Before implementing a new feature or changing the document format or keyboard behavior, open an issue describing the use case and the behavior you expect. For small bug fixes and typo corrections, you can open a pull request directly.

## Report a bug

Include your macOS and app versions, the steps to reproduce the problem, what you expected, and what happened. If the issue depends on the contents of a document, include a short example that reproduces it. Use only text you are comfortable sharing publicly.

## Propose a change

Submit changes of any size from a fork. The maintainer handles merges into `main`.

1. Create a working branch in your fork. Keep the product name **ROBOC Outline** when submitting a pull request to this repository.
2. Give each pull request a single purpose. Keep user-visible strings in the String Catalog. For changes to editing behavior, check how they affect Undo, Redo, and existing documents.
3. In Xcode, select the `SingleTextOutline` scheme, choose your Mac as the destination, and run the unit tests with **Product → Test**. If the change affects an interaction, also try it in the app.
4. Describe the purpose of the change, how you tested it, the results, and anything you have yet to verify. For visual changes, a screenshot of the affected area helps with review.

When updating the README or contribution guide, update the English and Japanese versions in the same pull request.

## Licensing your contribution

Only submit code you have the right to contribute under the project’s MIT License. If your contribution includes third-party code or assets, identify their source and license in the pull request. Accepted changes may ship in the official Mac App Store release. If you distribute a derivative app, see the [README’s guidance on names and icons](README.md#official-releases-and-forks).
