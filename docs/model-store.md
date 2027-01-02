# Model Store — server-only

The standalone RTL route has an Explore, Installed and Resources section. It
uses the authenticated, selected server for all live model actions. The offline
reference guide is opt-in and never claims that a listed candidate is presently
available. Existing pairing and transport protocols are unchanged.

* The new read-only `model_preflight` action checks source metadata, exact model
  revision/file selection, complete SHA256 metadata, remote GGUF length and
  4-byte magic, or an Ollama registry manifest and each blob's exact length.
  Remote redirects are bounded and allowlisted. An unknown/inaccessible source
  is not ready for transfer. Local size matches refer to metadata only; full
  GGUF SHA256 verification remains in the tracked server operation.
* Hugging Face uses immutable commit revisions. ModelScope uses the official
  OpenAPI search and a resolved immutable branch commit rather than a mutable
  branch or the last modified file's commit. Ollama accepts the public registry
  and Hugging Face registry, not arbitrary registry URLs; its installed
  manifest digest is verified against preflight before load.
* Compatibility is an estimate against actual free, unreserved cards on one
  selected host. Disk headroom is checked before transfer, then the backend
  checks again before mutation. Ollama's independently running daemon cannot
  safely be constrained per request, so managed activation conservatively
  leases all authorized idle host GPUs and checks actual `/api/ps` for full
  offload before publishing an active provider. Its storage location must be
  known for transfers (owned daemon or explicit OLLAMA_MODELS). An installed
  model can be checked offline with daemon metadata. No phone inference.
* The app's approval dialog is tied to the selected host epoch and returned
  model revision/digest. A reconnected epoch, changed manifest, insufficient
  disk/VRAM or failed source probe does not authorize the action.
* Installed GGUF/Ollama management, server progress, retained partial downloads,
  cancellation, verified start/stop, benchmark, and storage controls remain
  reachable. A truncated Ollama response or unverified GPU offload is a failure,
  not success.

References:
- https://huggingface.co/docs/huggingface_hub/en/package_reference/hf_api
- https://github.com/modelscope/modelscope_hub
- https://github.com/ollama/ollama/blob/main/manifest/paths.go
- https://docs.ollama.com/
