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
