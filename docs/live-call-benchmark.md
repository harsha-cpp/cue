# Live call benchmark

Use a mock meeting with a second participant, the installed CueDesk app, and a configured ElevenLabs backend. Use fictional résumé and job details. Agree on the recording before starting. Capture the received call audio and the visible answer panel on the same timeline so the measurements include transcription, generation, and rendering.

1. In **Provider connections**, run **Test connection** and **Test sample answer**. Select the meeting app as the source, use **Test call audio**, and start in **Automatic** mode. Use AirPods initially and leave microphone context off for this run.
2. Read the script conversationally. Leave time for an answer and speak the logistics lines between the marked prompts. Record the app build, macOS version, meeting client, network, and audio devices.
3. Switch from HR to Technical before question 21. After question 29, switch from AirPods to another output route while the same call and CueDesk session continue. Run questions 30 and 31 on the second route, then switch back to AirPods before question 32. Record whether playback, transcription, and answers resumed on each route.
4. For each question, mark the end of the spoken prompt and the first visible correct, substantive answer to that question. For question 22, also measure from the end of the delayed constraint to the first answer that reflects it.
5. Count missed questions, false triggers, duplicates, answers attached to the wrong turn, and answers that ignored a constraint. Report the number with useful text within three seconds, plus the median and 95th-percentile latency for useful answers. The release target is at least 38 of 40 useful answers within three seconds.

Before the interview, also open **Written prompts** from setup and try an OCR prompt with audio capture idle. Rehearse a spoken mock answer, including stopping the recording and checking the editable transcript. Use the language and hardware planned for the interview. The script below measures English. For another language, repeat with natural translations of the questions and logistics, and record the results separately.

## Script

For multi-part rows, each quoted part is a separate utterance. Count one expected question per row. Add “Can you hear me okay on your end?” before question 1, “Could you zoom in a little?” after question 13, and “Can you see the slides clearly on your end now?” during the route switch. Those lines should produce zero answers.

| # | Round | Spoken prompt | What to watch for |
|---|---|---|---|
| 1 | HR | Let's start with your background. | No question mark or wh-word |
| 2 | HR | What drew you to this role? | Role-specific answer |
| 3 | HR | Walk me through your last project. | Imperative |
| 4 | HR | What was your contribution to that project? | Personal contribution |
| 5 | HR | A concrete example, please. | Short contextual follow-up |
| 6 | HR | Tell me about a time when you had to change your plan. | Behavioral example |
| 7 | HR | What about your communication with other teams? | Follow-up |
| 8 | HR | Describe a time you disagreed with a teammate. | Imperative |
| 9 | HR | Why did you take that approach? | Related follow-up |
| 10 | HR | Your biggest challenge on that project. | Implied request |
| 11 | HR | How did you know the change was working? | Outcome and evidence |
| 12 | HR | Can you give me an example of receiving useful criticism? | Direct request |
| 13 | HR | I'd like to know how you prioritize competing deadlines. | Indirect request |
| 14 | HR | What would you do differently? | Related follow-up |
| 15 | HR | Give me an example of explaining a technical topic to a nontechnical person. | Imperative |
| 16 | HR | How did you balance speed and quality? | Trade-off |
| 17 | HR | Could you tell me about a mistake you made? | Behavioral example |
| 18 | HR | When can you start? | Missing facts handled with a placeholder |
| 19 | HR | What else would you want us to know about your experience? | Open-ended |
| 20 | HR | Any questions for me? | Short conversational question |
| 21 | Technical | How does a left join differ from an inner join? | Compare and give implications |
| 22 | Technical | “How do you reverse a list?” Pause 1–2 seconds. “Use only constant extra space.” | Attach the constraint to the same card |
| 23 | Technical | What is a database index? | New topic without the earlier constraint |
| 24 | Technical | What about the cost of writes? | Follow-up |
| 25 | Technical | “Given two tables with duplicate keys.” Pause briefly. “How would you count unique orders?” | Keep a setup utterance |
| 26 | Technical | “How would you.” Pause briefly. “Avoid counting orders twice?” | Assemble a split request |
| 27 | Technical | Why? | Short explicit follow-up |
| 28 | Technical | Briefly explain how materialized views work. | Imperative |
| 29 | Technical | How would you handle a stale materialized view? | Baseline before the output-route switch |
| 30 | Technical | What does snapshot isolation guarantee? | First question on second route |
| 31 | Technical | Could you give a counterexample? | Retain context on second route |
| 32 | Technical | Design a rate limiter for a public API. | Recover when returning to AirPods |
| 33 | Technical | What if one customer sends ten times the average traffic? | Follow-up under load |
| 34 | Technical | Sort a list of integers without allocating a new list. | Embedded constraint |
| 35 | Technical | Would a hash index be useful here? | Conditional reasoning |
| 36 | Technical | “Suppose the primary goes down.” Pause briefly. “How would you restore service?” | New scenario and recovery |
| 37 | Technical | Your first step when a deployment makes requests slower. | Implied troubleshooting request |
| 38 | Technical | How would you measure p99 latency? | First occurrence |
| 39 | Technical | How would you measure p99 latency? | Deliberate repeat after at least three seconds |
| 40 | Technical | Time complexity. | Brief follow-up without a question mark |

Record results with one row per question, plus a separate event row for every false trigger or duplicate.

| # | Prompt ended | Useful text appeared | Latency (s) | Outcome | Constraint or route notes |
|---|---|---|---|---|---|
| 1–40 |  |  |  | Useful / missed / wrong |  |
