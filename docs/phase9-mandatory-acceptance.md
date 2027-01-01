# Independent mandatory acceptance (phase 9)

The exact user-approved proposal is authoritative. Its existing approval hash
binds the proposal; neither an app implementation nor its visible test is
available to the independent proposal generator.

## Supported contract, and limits

The counter contract compiler recognizes a narrowly specified, fully explicit
eight-row keyed counter grammar: title and initial label, increment by one,
two-tap example, reset to initial, offline, no account, ephemeral state and no
other features. It validates the corresponding acceptance text exactly; if
recognized but inconsistent, preparation fails rather than guessing. This
does not parse arbitrary natural language or claim broad semantic coverage.
Nonmatching project specs retain the existing independent-test generator
and its validation. Extending deterministic coverage requires another explicit
contract grammar or approved structured specification.

| Approved obligation | Required observable check |
|---|---|
| Launch title and count | Title and keyed initial count |
| Increment | 1, 2 and 4 successive increments |
| Two taps | Assert original two-tap result |
| Reset | Reset at exactly two increments and at four; also reset at initial state |
| Offline | Required workflow in isolated worker with external network unavailable |
| No account | Guest workflow starts and completes without any authentication inputs |
| No persistence | Change state, observe change, dispose widget tree, relaunch, observe initial, increment again |
| No other features | Exercise only the declared controls with their exact labels; full feature-scope inspection is still separate |

The last three policy constraints (global network policy, account policy,
complete feature scope) and cold operating-system process restart cannot be
certified by widget tests. Required follow-up is explicitly listed in the
contract. The widget lifecycle check is not a device restart.

## Bounded supplemental model

For a recognized contract the controller renders the required graph first.
The local model may select one additional edge recipe (double reset, two reset
cycles, or fresh widget then another reset) with 3–6 taps. It sees only the
approved requirements/acceptance and recipe vocabulary, not generated code,
visible tests, hidden tests or execution output. The controller computes
expected values and renders Dart; model-supplied values, keys, code, duplicate
JSON fields and unknown operations are rejected. A malformed model selection
or unavailable provider retains the mandatory tests and explicitly marks the
supplemental edge rejected or unavailable in the generation provenance.
A rejected or skipped supplemental model test is not evidence of model success.

The verified bundle retains the existing hash, duplicate-test guard, immutable
test inputs and isolated runner. The model cannot alter the mandatory graph.
Passing a sealed test bundle is not evidence of testing a real phone, cloud
GPU, policy compliance or arbitrary app generation.
