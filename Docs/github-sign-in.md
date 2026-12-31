# Sign in with GitHub

On a Mac with the GitHub CLI (`gh`) installed, OpenConvoy uses `gh` for
everything GitHub: listing repositories, cloning, pushing and pull requests.

On a Mac without `gh`, **Settings ▸ Connections** and the repository picker
offer **Sign in with GitHub** instead. It uses GitHub's
[device flow](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow):
OpenConvoy shows a short code, opens github.com/login/device, and the person
approves there. The token is kept in the login keychain (service
`OpenConvoy GitHub`) and used for the REST API and, through a git credential
helper that reads it from the environment, for `git clone`, `fetch` and
`push`. It is never put on a command line.

Scopes: `repo` (private repositories, push, pull requests) and `read:org`
(so organization repositories are listed). It reaches github.com only; GitHub
Enterprise still needs `gh`.

## The OAuth app

Device flow needs an OAuth app's client ID. The client ID is not a secret and
the device flow needs no client secret, so it ships in the app
(`GitHubDeviceFlow.bundledClientID`).

To register one:

1. github.com ▸ Settings ▸ Developer settings ▸ OAuth Apps ▸ **New OAuth App**
   (or the same under an organization's settings).
2. Application name `OpenConvoy`, homepage `https://openconvoy.com`,
   authorization callback URL `https://openconvoy.com` (device flow doesn't
   use it, but the form needs one).
3. Tick **Enable Device Flow**, then **Register application**.
4. Copy the **Client ID** into `GitHubDeviceFlow.bundledClientID`. Do not
   generate a client secret.

For a fork or a test build, `OPENCONVOY_GITHUB_CLIENT_ID` or
`defaults write dev.gowtham.openconvoy openconvoy.githubClientID <id>`
replaces the bundled one. `OPENCONVOY_GITHUB_TOKEN` gives a token directly.
