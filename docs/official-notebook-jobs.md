# Official free notebook workflows

This is a separate mobile workflow, not an authenticated Colab Super live backend.
Existing signed server handshake, tunnel pairing, GPU sharding and live chat are unchanged.

* Colab Free: button opens the official interactive Colab site. The user runs
  their notebook there; free runtimes do not offer guaranteed remote-controlled
  inference or rendering. See https://research.google.com/colaboratory/faq.html.
* Kaggle: a personal API token is verified against Kaggle's official OAuth
  IntrospectToken endpoint. The optional secure-storage record is separate from
  existing live credentials. It contains only the credential, account, and last
  private job identity, not the Python code or output. Remove it with Disconnect.
  Generate the token at https://www.kaggle.com/settings/api; never send it in chat.
* The user explicitly starts a new randomly named private Python script job in
  their own account. Internet is disabled; GPU is opt-in and quota-dependent.
  Requests use the official SDK's JSON wire format, a 20-minute requested runtime
  cap, and no automatic write retries. Only user-reviewed scripts for eligible
  personal, non-commercial data science/ML tasks. The default script checks
  GPU availability and saves a JSON result; it does not host a server.
* Status and output list address the exact returned version. Polling runs while
  the dialog is visible for at most 20 minutes, then manual refresh is available.
  Unknown or timed-out submissions remain unconfirmed; review the notebook on
  Kaggle before starting another. Disconnecting removes local credentials but
  does not cancel a remote job; manage cancellation on the official Kaggle site.
* Text preview only (256 KiB); other files are viewed/downloaded on Kaggle.
  Output URLs send no credential and redirects fail closed. No raw API errors
  are printed or logged. No paid inference or other endpoints are called.

Protocol sources (public repositories checked at these commits):
- https://github.com/Kaggle/kaggle-sdk-python/tree/0d773843bd91f26f34d1f61636ce4dec2f5a98c6
  (KernelsApiService, OAuthService, wire types, HTTP client).
- https://github.com/Kaggle/kaggle-cli/tree/241fe47220bd8b960b2055d9bfa1e736104f63f6
  (kernels_push, kernels_status, kernels_output).
- https://www.kaggle.com/terms and https://www.kaggle.com/docs/notebooks.

Local tests use a fake RPC and secure vault. A real account token, private
notebook, GPU quota, device secure storage, and official-site login are required
for a live test. No live job is created by the test suite. Wire compatibility
and actual mobile installation remain unverified until that test succeeds.

## Official editor handoff (Phase 9 follow-up)

* Kaggle documents external Jupyter notebook editors and its own Open in
  Colab integration. It does not document a third-party mobile callback
  that transfers the private VS Code URL. Use the official Copy button,
  return to Colab Super, then tap "استيراد الرابط المنسوخ وربطه". Only that
  explicit tap reads the OS clipboard; the strict Kaggle URL allowlist
  is unchanged. No background clipboard monitoring, no extracting provider
  credentials from DOM or cookies, and no persistence of the link.
  The link is scoped to the user who created it; check the current account
  before importing. This is a two-gesture fallback, **not** automatic
  provider handoff or an authenticated GPU backend.
* Colab official read-only preflight uses GET /v1beta/subscription before
  GET /v1beta/runtimespecs, requests no allocation, and distinguishes
  eligibility from availability. A registered native OAuth client and real
  account consent still need to supply the short-lived scoped token.
  No pasted token UI or write scope is introduced. Unknown tier,
  authorization failure, non-200 responses, and redirects fail closed.
* Official docs: https://www.kaggle.com/docs/notebooks ;
  https://developers.google.com/colab/api/reference/rest/v1beta/TopLevel/getSubscription ;
  https://developers.google.com/colab/api/reference/rest/v1beta/runtimespecs/list ;
  https://developers.google.com/identity/sign-in/ios/start-integrating .
  Listing assigned runtimes itself requires the separate full Colab OAuth
  scope: https://developers.google.com/colab/api/reference/rest/v1beta/runtimes/list .
  OAuth test-user token expiry must not affect other phone profiles.
* Live registration attempt on 2027-01-01: Google Cloud credentials
  console returned HTTP 403 in the available browser. No OAuth client was
  created and no runtime was allocated. Real provider handoff and iPhone
  clipboard/system consent still require a live pilot; no GPU inference
  or live Colab account eligibility is claimed here.

### Compatibility with the previous ColabDeck flow

Read-only comparison with the prior public build at
`377f1b938a754dffc4f95b81baa92d2cea445fad` (ColabDeck-Build-Lab):
the previous launcher started cloudflared with a localhost origin, returned
a temporary HTTPS URL, displayed an app link/QR, and monitored the tunnel
independently of the server. The current SelfHosted_QuickConnect notebook
already implements the same Run → temporary HTTPS → app link/QR experience
for a host owned by the user where inbound tunneling is permitted, with
pinned binary digest, signed backend identity and one-time grants instead
of copying long-lived credentials into a deep link.

This comparison does not justify removing the managed-runtime guard:
Google's free managed Colab limitations prohibit bypassing the notebook UI
and remote control; see https://research.google.com/colaboratory/faq.html.
The provider's supported external Jupyter transport is the safe Kaggle
route. The full automatic managed-runtime handoff remains unverified; the
owner-operated tunnel is not advertised as a substitute for free Colab.
