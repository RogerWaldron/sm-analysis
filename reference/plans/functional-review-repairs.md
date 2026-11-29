# Functional review repairs

| Findings | Repair | Verification |
| --- | --- | --- |
| FP-01, FP-02 | Supply the bundle purpose string and make local capability a prerequisite for speech recognition. | Inspect the packaged plist and exercise the unsupported recognition path. |
| FP-03 | Stage the latest editor state when the delayed effect runs. | Change the aspect between editing and staging and compare the staged revision. |
| FP-04 | Preserve identical source and destination files and copy replacement footage before installing it. | Re-export from the existing asset and exercise a failed replacement. |
| FP-05, FP-06 | Gate pruning on complete evidence and isolate each accepted database entry. | Exercise a failed continuation, a full window, and a rejected entry replay. |
| FP-07 | Derive session metrics from the matching observation history. | Check anonymous, individual-account, and combined-account results, including history beyond the chart limit. |
| FP-08 | Order current window transitions by scrape time and preserve valid earlier history. | Compare reversed arrivals and try stale pruning against a newer window. |
| FP-09 | Migrate replacement keys to include account identity. | Open a v11 database and refresh two named accounts independently. |
| FP-10, FP-12 | Respect other topics and newer per-post evidence when applying a complete window. | Compare delivery orders and retain an unrelated observation after pruning. |
| FP-13 | Retain timestamped favorite evidence across a freeze and apply eligible observations on re-entry. | Compare rank, history and metrics after late re-entry. |
| FP-14, FP-19 | Migrate checks and niche data to normalized session keys while retaining display labels. | Replay simultaneous independent checks and replace accented account labels on fresh and upgraded stores. |
| FP-11, FP-20 | Resolve one session per request and use it for credentials, enrichment, and storage. | Switch accounts between requests and check the selected frozen set and storage account. |
| FP-15, FP-17 | Bound metric carry-forward by collection time and chart history by the selected series. | Replay sparse older observations and add 120 ranks from another account. |
| FP-16 | Carry rejected-entry details and saved counts into refresh outcomes. | Exercise partial acceptance and total rejection through refresh completion. |
| FP-18, FP-21 | Validate editor inputs after each suspension and propagate preview staging failures. | Change inputs while recognition or generation is pending and inject a failed stage. |

| FP-22 | Unify equivalent account labels in ranking state during upgrade and when applying a sync. | Upgrade colliding labels and refresh with case and canonical Unicode variants. |
| FP-23 | Persist per-window removal decisions and apply them during Swift partitioning. | Prune a post shared across accounts, reload, and verify scoped visibility and later re-entry. |
| FP-24 | Give window observations an identity that includes the topic and window, while accepting retries of legacy checks. | Submit overlapping topic scrapes in both orders, replay them, and reject changed data for one identity. |
