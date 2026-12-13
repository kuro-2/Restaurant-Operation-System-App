# Signing material (never committed)

Place release keystores / certificates here **locally only**. This folder is git-ignored except for this
README, and agents are denied edit access via `.claude/settings.json`.

- Android: `upload-keystore.jks` + `key.properties` (storePassword, keyPassword, keyAlias, storeFile)
- iOS: managed by Codemagic / Xcode automatic signing (App Store Connect API key in CI secrets)
