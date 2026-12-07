# Make.com: Webhook → AI Pipeline, and a production-style lead router

Two levels of Make.com work in one repo:

1. **The first demo** (`scenario.json`): a custom webhook receives posted data and the AI turns it into a short bullet summary.
2. **The lead intake router** (`blueprints/`): a multi-route scenario built the way a client's live account needs it. It has de-duplication, validation, error handling that alerts, automatic retries, an AI step with a fallback, and a scheduled daily digest. Every path below was run live in Make and checked in the execution inspector (screenshots in `docs/screenshots/`).

## Watch it work

[![Make.com lead router demo](docs/media/makecom-lead-router-cover.png)](docs/media/makecom-lead-router-demo.mp4)

[Watch the demo (MP4, 85 seconds, opens in GitHub's player)](docs/media/makecom-lead-router-demo.mp4): the 8 live test events going through the router, including the duplicate that gets blocked, the SMS provider that fails, the CRM that is retried and parked, and the AI step that fails while the lead still gets through. Captions: [`makecom-lead-router-demo.en-GB.srt`](docs/media/makecom-lead-router-demo.en-GB.srt). Test events only; the SMS, CRM and fulfilment calls go to a test endpoint.

How many leads slip away when a scenario fails quietly? **We can build this for your business**, wired to your own phone line, forms and CRM. And this is only the start: it is one of over 50 tested AI and automation builds on this profile.

---

## The lead intake router

![Scenario diagram](docs/screenshots/01-scenario-diagram.png)

A business sends three kinds of lead event to one webhook: a **missed call**, a **web form**, or an **order**. The scenario:

| Step | Make module | What it does |
|---|---|---|
| 1 | Webhooks > Custom webhook | Receives the JSON event |
| 2 | Data store > Check the existence of a record | Has this `event_id` been seen before? |
| 3 | Router (4 routes, each with a filter) | Sends the event down exactly one route |
| Route 1 | Tools > Set variable, HTTP | **Missed call:** builds a text-back message (with STOP wording) and sends it in the same form-encoded shape Twilio's Messages API uses. **This is a no-op mock:** it posts to an echo endpoint and no SMS is sent. |
| Route 2 | AI module, HTTP | **Web form:** the AI writes a one-line summary and a High/Medium/Low priority, then the lead is posted to a CRM endpoint (mock) |
| Route 3 | Iterator, Set variable, Text aggregator, HTTP | **Order:** loops over each order line, works out line totals, combines them back into one order total, and sends it to fulfilment (mock) |
| Route 4 | Webhook response 409 | **Duplicate or invalid:** rejects it with a reason. Invalid means a missing `event_id`, a phone number not in E.164 format, or an unknown type. |
| Each good route | Data store > Add a record, Webhook response 200 | Remembers the `event_id` (so a retry from the sender is caught) and answers the caller |

### Error handling (the part most broken scenarios are missing)

| Where | Handler | Behaviour proven live |
|---|---|---|
| SMS send fails | Error route: **alert** (HTTP post with the error type and message) then **Ignore** | Provider returned 500; the alert carried `ConnectionError` / `Error: 500 Internal Server Error`; the run finished cleanly |
| CRM call fails | **Break** with automatic retry (3 attempts, 1 minute apart) and incomplete executions switched on | CRM returned 503; Make retried 3 times, then parked the run as **Unresolved** in Incomplete executions so nothing is silently lost |
| AI step fails | **Resume** with a fallback summary | Bad model name forced an error; the lead still reached the CRM with "AI step unavailable; raw message kept for a human" |
| Same event sent twice | Data store check plus Add record (no overwrite) | Second send got HTTP 409 "duplicate event_id"; the no-overwrite insert is a second safety net |

### Scheduled variant: daily lead digest

![Digest output](docs/screenshots/10-scheduled-digest-ai-output.png)

Runs on a daily schedule (08:00). Searches the data store for events from the last 24 hours, aggregates them into one line per event, has the AI write a 3-line digest (counts first, then anything urgent), and posts it (mock endpoint, swap for email or Slack). If the AI step fails, a Resume handler sends the raw lines instead.

## Tested live (6 Dec 2026, Make free plan)

Final clean run, after clearing the data store and the incomplete-executions queue:

| # | Test payload (`test/payloads/`) | Result | Make run ID | Operations |
|---|---|---|---|---|
| 1 | Missed call | HTTP 200, route missed_call, SMS mock called | 4cf621f0da08 | 6 |
| 2 | Same event again | HTTP 409 "duplicate event_id" | f157c99468be | 3 |
| 3 | Web form | HTTP 200, AI summary and priority, CRM posted | 7cf613713500 | 6 |
| 4 | Order, 3 lines | HTTP 200, `order_total` 72.99 (2×8.50 + 1×19.99 + 3×12) | 98f3864e0c39 | 11 |
| 5 | Phone not in E.164 | HTTP 409 "invalid" | ce02e5e40c02 | 3 |
| 6 | SMS provider down | Alert sent with the error, run ignored the failure | e8060356801c | 5 |
| 7 | CRM down | Break: 3 automatic retries, then Unresolved in Incomplete executions | 961f246c4d55 | 4 |
| 8 | AI step fails | Resume fallback text used, lead still posted | 157cde118224 | 6 |
| 9 | Daily digest (run on demand) | AI digest: "4 lead events today: 1 missed call (Sam), 2 web form leads (Jo Rivera, Chris), and 1 order (Lina, 3 lines)" | 979dbdc31168 | 4 |

Whole build and test session, including debugging: 228 operations of the free plan's 1,000 a month.

## Limits (honest)

- **No real SMS, CRM or fulfilment system.** Those three calls go to an echo endpoint (`httpbin.org/anything/...`). The SMS call uses Twilio's field names (`To`, `From`, `Body`), so moving to the real Twilio module or API only changes the URL and adds credentials, but that last step has not been run here.
- **De-duplication is check-then-insert.** Two copies of the same event arriving in the same second could both pass the check. The no-overwrite insert then catches the second one as a warning, but by then its side effect has already run. For hard guarantees, insert the record first and treat a duplicate-key error as "already handled".
- The HTTP calls use Make's classic HTTP module, which Make now labels "legacy". It still runs, but a new build would use the current HTTP app.
- The digest scenario was switched off after testing so it doesn't spend the free plan's operations every day. Its daily 08:00 schedule is saved in the blueprint.

## Files

- `blueprints/lead-intake-router.blueprint.json` and `blueprints/daily-lead-digest.blueprint.json`: exported from the live scenarios. Import with **Scenarios → Create → Import blueprint**, then pick your own webhook, data store (fields: type, from, name, summary, total, status, received_at) and AI connection.
- `test/payloads/`: the 8 test events. `test/fire.sh` sends them all (`MAKE_HOOK_URL=... ./test/fire.sh`). The webhook address is not stored in this repo.
- `docs/RUNBOOK.md`: how to debug a broken Make scenario, written from what actually broke during this build.
- `docs/screenshots/`: execution inspector evidence for every row in the test table.
- `scenario.json`: the original 3-step webhook → AI demo.

---

## The first demo (Oct 2026)

A custom webhook receives a raw POST, the AI summarises it into bullet points, and the output is ready for any downstream module. It uses Make's native webhook instead of a Google Forms connector. Google blocked the Forms connection at the OAuth step, and the webhook needs no extra account permissions anyway. Tested live with a sample customer enquiry. The AI returned 3 accurate bullets, confirmed in Make's execution inspector.

---
Part of a small portfolio of tested automation and AI builds: see [ParishSynthMind](https://github.com/ParishSynthMind) for the others.

## Tech stack

Make.com (webhooks, router and filters, data store, iterator, text aggregator, HTTP, error handlers Break / Resume / Ignore, scheduling), with an AI text model through Make's own AI provider (swappable).
