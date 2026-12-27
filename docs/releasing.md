# Releasing

For the maintainer. Releases are built, signed and published from one Mac, so no signing key is ever on GitHub.

## Every time

1. Raise `version` in `Sources/AgentShiftCore/Support.swift`, and add a section with that number to `CHANGELOG.md`. People see it in the app when they update.
2. Commit, push, and wait for CI.
3. Run `scripts/release.sh`. It takes a few minutes, mostly waiting for Apple.

`scripts/release.sh --try` does everything except talking to Apple and publishing.

The website always links to the newest release, so it needs no change. Installed copies look for `appcast.xml` in the newest release once a day and update themselves.

## Once per Mac

- **A Developer ID Application certificate**, so macOS opens the app on other Macs. In Xcode > Settings > Accounts > Manage Certificates, click + and choose Developer ID Application. It needs a paid Apple Developer account, and only the Account Holder can create one. The name on the account is visible in the app's signature.
  If Xcode says you aren't the Account Holder although you are, use a certificate signing request on [Apple's website](https://developer.apple.com/account/resources/certificates/add) instead.
  The certificate lasts about a year. Copies people already have keep working after that, but a new release needs a new certificate.
- **A sign-in for Apple's notary service**, saved as `agentshift`:
  `xcrun notarytool store-credentials agentshift --keychain ~/Library/Keychains/login.keychain-db --apple-id … --team-id …`
  It asks for an app-specific password from [account.apple.com](https://account.apple.com). In the login keychain, releases also work while the screen is locked.
- **The key that signs updates**, in the keychain as "AgentShift updates". Its public half is in `scripts/build-app.sh`. Keep a copy of the private half in a password manager.

If the update key is ever lost, make a new one and release with a certificate from the same developer account. Sparkle accepts a new key as long as the account stays the same, and a renewed certificate counts as the same. If the key and the account change at once, everyone has to download the app again.
