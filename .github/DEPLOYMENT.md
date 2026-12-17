# Automated test distribution

Proactiview uses GitHub Actions for repeatable quality checks and test-store distribution.

## Cost controls

- The repository is public and uses only standard GitHub-hosted runners.
- Workflows have timeouts and concurrency limits.
- Store publishing targets Google Play internal testing and Apple TestFlight only.
- Production releases always remain manual.

## Required environments

Create these protected GitHub environments without paid deployment protection rules:

- `google-play-testing`
- `app-store-testflight`

## Google Play configuration

Add these environment secrets to `google-play-testing`:

- `ANDROID_UPLOAD_KEYSTORE_BASE64`
- `ANDROID_UPLOAD_KEYSTORE_PASSWORD`
- `ANDROID_UPLOAD_KEY_PASSWORD`
- `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`

Add this environment variable:

- `PROACTIVIEW_REPORT_ENDPOINT`

The Google service account must be restricted to Proactiview and internal-testing releases. It must not have financial or production-release permissions.

## App Store Connect configuration

Add these environment secrets to `app-store-testflight`:

- `APPLE_DISTRIBUTION_CERTIFICATE_BASE64`
- `APPLE_DISTRIBUTION_CERTIFICATE_PASSWORD`
- `APP_STORE_CONNECT_API_KEY_BASE64`
- `APP_STORE_CONNECT_KEY_ID`
- `APP_STORE_CONNECT_ISSUER_ID`

Add this environment variable:

- `APPLE_DEVELOPMENT_TEAM`

The App Store Connect key should be a team key with access to Proactiview builds and TestFlight. The certificate should be an Apple Distribution certificate exported as a password-protected PKCS#12 file.

## Release flow

1. Update and verify the user-facing version name when required. Test delivery assigns unique build numbers automatically.
2. Push the completed code to `main` and wait for both quality workflows.
3. Create a version tag such as `v4.4`.
4. GitHub Actions uploads Android to internal testing and Apple builds to TestFlight.
5. Apple delivery waits for processing and assigns both platform builds to `wewnetrzni` and `Testerzy zewnętrzni`.
6. Verify test results before any manual production release.

Both publishing workflows can also be started manually from the Actions page.

## Recovery and maintenance

- `Assign existing TestFlight build` can safely reassign an existing build number to the configured test groups. Repeated runs are idempotent.
- Failed Android lint and Apple test reports are retained for seven days.
- Localization validation blocks newly missing keys while allowing the existing translation backlog to be reduced gradually.
- Dependabot proposes grouped non-major Android and GitHub Actions updates every Monday. Merge only after all quality checks pass.
- GitHub's built-in Actions notifications report workflow failures without an external paid service.
