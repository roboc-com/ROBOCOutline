# ROBOC Outline

English · [日本語](README.ja.md)

ROBOC Outline is a macOS outline editor that lets you work with headings and body text in a single editor. Fold a section to see the shape of a document, or change a heading’s level as you reorganize it. Documents are saved as plain text, so you can read them in other editors.

Open a folder as a workspace to browse and open several documents from its file list. Use the heading navigator to jump to a section in a long document, or search across documents in the workspace.

This is the official development repository. The maintainer develops the app here, reviews community pull requests, and releases the Mac App Store edition from this repository. Development builds also use the product name **ROBOC Outline**.

## Build on macOS

ROBOC Outline runs on macOS 14.6 or later. To build with Xcode, run this command from the root of the repository:

```sh
xcodebuild -project SingleTextOutline/SingleTextOutline.xcodeproj \
  -scheme SingleTextOutline -configuration Debug \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

To run the app in Xcode, open the same project, select the `SingleTextOutline` scheme, and choose your Mac as the destination. Choose **Product → Test** to run the unit tests.

## Official releases and forks

The official app is available on the Mac App Store as [ROBOC Outline](https://apps.apple.com/jp/app/roboc-outline/id6783617247). The source code is available under the [MIT License](LICENSE). Permission to use the official app name or icon as branding for a derivative app is outside the scope of that license.

When you distribute a derivative app, use a different app name and your own icon. You are welcome to acknowledge its origin with wording such as “Based on ROBOC Outline.” You can keep the original name when preparing a pull request or testing a build locally.

## Report a bug or contribute

Use GitHub Issues to report bugs or suggest features. To propose a change, see the [contribution guide](CONTRIBUTING.md).
