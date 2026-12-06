# Runbook: debugging a broken Make.com scenario

Written from what actually broke while building the lead intake router (6 Dec 2026). Every symptom in parts 1 and 2 happened during this build and was fixed as described. Part 3 (Twilio) was **not** reproduced here; it's a reference checklist, labelled as such.

## 1. Where to look, in order

1. **History tab** (scenario → History). One row per run with status, operations and credits. Click a run to open the **execution inspector**: every module shows a bubble, and clicking the bubble shows the exact input and output bundle for that run. This is the single most useful screen.
   - The right-hand **simple log** lists every module in order, plus "The bundle did not pass through the filter" for routes that were skipped. That tells you straight away *which* filter stopped the data.
2. **Incomplete executions tab.** A run that hit a **Break** handler (or a warning while "Allow storing of incomplete executions" is on) is parked here with its attempts count. **The History row for that run can still say "Success"**, so a green History list doesn't prove nothing is stuck. Check this tab too (screenshot 12).
3. **Scenario log warnings.** If the scenario switches itself off, History shows "Scenario was deactivated because of initialization errors". That's a blueprint problem, not a data problem (see 2.1).
4. **Replay.** Each History run has a **Replay** button that re-runs it with the same trigger data. Useful after a fix, but replaying a run that already wrote to a data store will hit your own de-duplication. That's expected.

## 2. Failures hit during this build

### 2.1 "Scenario failed to initialize" (webhook answers HTTP 500, scenario switches itself off)
- **Cause found:** the blueprint failed validation (*"Scenario validation failed - N problem(s) found"*). No module ran and no operations were used. Two real causes here:
  - An error-handler route mapped `{{error.message}}`. Inside an error route you must reference the **failed module's** error: `{{11.error.message}}` and `{{11.error.type}}`, where 11 is the failing module's ID.
  - A formula inside a raw JSON body used escaped quotes (`replace(x; "\""; "'")`). Make rejected it.
- **How it was found:** a cut-down copy of the scenario on a spare webhook, adding modules back one at a time until validation failed. The validation error doesn't name the module, so halving the scenario is the quickest way to find it.
- **Fix for free text in HTTP bodies:** send it **form-encoded** (body type `application/x-www-form-urlencoded`, one field per value) rather than building a JSON string by hand. Quotes and line breaks in the AI output or customer messages can't break it. That's also the shape Twilio's API expects.

### 2.2 Every route skipped; webhook replies only "Accepted"
- **Symptom:** the caller got `Accepted` instead of the scenario's own response, and the run used only 2 operations.
- **Meaning:** no Webhook response module ran, so Make sent its default reply. In this case no router filter matched at all.
- **Cause found:** the filter referenced `{{2.exists}}`, but the Data store "Check the existence of a record" module outputs **`exist`**. The inspector *label* says "Exists". An unknown field is just empty, so the filter quietly failed.
- **Lesson:** don't trust the label. Check the raw key. A quick way: a throwaway scenario whose Webhook response body echoes `{{2.exist}}|{{2.exists}}|{{2.result}}`; whichever comes back filled is the real key. The same thing happened twice more:
  - The AI text module's output is `result`, not `textResponse`, so the AI summary silently went missing from the CRM post and the data store.
  - Data store **Search records** returns fields under `data`: `{{1.data.type}}`, not `{{1.type}}`. The digest came out as blank rows, and the AI correctly replied that it had nothing to report rather than inventing a digest.

### 2.3 Duplicate let through: the "already seen" check said false
- **Symptom:** a repeated `event_id` went down the normal route again. It was only caught at the end by the Data store insert's "Duplicate key error" warning, after the SMS step had already run.
- **Cause found:** the wrong output key above (`exists` instead of `exist`). An empty value made the "not seen yet" filter pass every time.
- **Fix:** use the right key, and turn the boolean into text inside the filter, `{{if(2.exist; "seen"; "new")}}` **equals** `new`, so the comparison is easy to read and check in the inspector. Keep the insert with *overwrite off* as a second safety net.

### 2.4 Wrong totals from an aggregator
- **Symptom:** order total 1719.99 instead of 72.99.
- **Cause:** the Text aggregator's row separator wasn't applied, so line totals 17, 19.99 and 36 were glued together as text before being summed.
- **Fix:** end each row with `;` yourself and sum the split values with empty items removed: `sum(remove(split(text; ";"); ""))`. Then check the number in the inspector, not just that the run is green (screenshot 06).

### 2.5 Old requests replaying into a new scenario
- **Symptom:** a freshly activated test scenario ran several times on its own.
- **Cause:** requests sent to a webhook while its scenario was failing to initialise were **queued on the webhook** and delivered as soon as a working scenario was attached.
- **Lesson:** after fixing a broken scenario, expect the backlog to run. Check the webhook's queue (Webhooks → the hook) before switching it on. If those queued events have side effects (texts, CRM writes), clear the queue first.

### 2.6 Break retries finish with the run still unresolved
- What happened with CRM returning 503: Make stored the run, retried it 3 times at the set interval, then left it **Unresolved** in Incomplete executions. It does **not** alert anyone by itself. Someone has to check that tab, or you add an alert route, or you watch it through the Make API (`GET /dlqs?scenarioId=...`).
- Fix the downstream system first, then retry the incomplete execution from that tab (or delete it if the event was handled another way).

## 3. Twilio-specific checks (reference, not reproduced in this build)

No Twilio messages were sent in this build (the SMS step is a labelled no-op mock), so none of these were hit here. These are the first places to look on a broken Make + Twilio missed-call text-back:
- **Wrong trigger:** the incoming-call webhook fires before anyone knows the call was missed. Use the Dial **action URL** or the call **status callback**, and act only when `DialCallStatus` is `no-answer`, `busy`, `failed` or `canceled`.
- **Empty fields:** Twilio posts **form-encoded** data, not JSON. If the Make webhook's data structure expects JSON, `From`, `To` and `CallSid` arrive empty.
- **Repeated texts:** Twilio retries callbacks that don't get a quick answer. Respond straight away with a Webhook response, send the SMS afterwards, and de-duplicate on `CallSid` (same pattern as section 2.3).
- **Common send errors** to look for in the failed module's output: 20003 (authentication), 21211 (invalid "To" number), 21608 (trial account, number not verified), 21610 (recipient replied STOP), 30007 (carrier filtered the message). In the US, unregistered A2P 10DLC traffic is filtered by carriers, so check the number's registration before suspecting the scenario.
