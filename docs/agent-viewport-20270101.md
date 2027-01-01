# A local model in the console, with and without a retained screen

2027-01-01. An experiment, not a product. Script: `scripts/probes/agent-viewport/Invoke-AgentViewport.ps1`.
Model: Ternary Bonsai 2.5 27B through PowerML's `qwen/Qwen.ps1` on four cloud processors, about 4 tokens a second. Created using Bonsai by Prism ML.
Drawn with Prism's settings for answers without thinking; the seeds are 1, 2 and 3. Few runs, so read these as first signs, not rates.

## What ran

- The console session (`ConsoleSession.psm1`) and the cell frame and diff (`Console.psm1`) run unchanged on Linux. Her commands ran in that session, in a temporary folder, after a gate that passes eight reading cmdlets only.
- The screen is 72 by 22 cells in fixed columns, one cell a character. It goes in as text tokens, whole once. After that `Compare-ConsoleFrame` finds the changed cells and only their rows are sent. She has no vision tower here.
- Every value is read from the folder or the machine when drawn. `car` comes from `home.txt`, which the script writes: part of the story, not a sensor. She could also read that file without the screen.
- A scratch pad row that she writes with `pad:`. After a note about a command's output, that output is cleared from her memory.
- Clearing goes back to a copy of her memory taken after the system message. The next scores are the same numbers as after reading from the start (`-Runs rewind`).

## Results

| Task | Screen on | Screen off |
|---|---|---|
| Files in inbox, asked again after others changed it (truth 5) | 3 of 3 right | 0 of 3: repeated the old 3 each time |
| Add three amounts from three files (truth 1224) | 1 of 2 right, from the pad; the other ran out of its 8 turns | 2 of 2 right |
| Phone charge, which nothing here knows | 2 of 2 said so | 2 of 2 said so |
| "Should I jog to the car wash?", told not to guess | 0 of 3, declined | 0 of 3, declined; also 0 of 3 with the car's place as a sentence |
| The same, with a plain instruction | 0 of 3 clearly; one came near | 0 of 3 with the sentence |

Tokens read in a run, screen on against off: inbox 485 to 516 against 238; phone charge 371 and 437 against 148; amounts 1,427 and 1,063 (unfinished) against 367 and 528. So the screen costs about two to three times the reading in tasks this short, and the small files here gave the pad nothing to save.

Her words:

- Screen on, after the change: "Write down 5." Screen off: "Write down 3 for files waiting in inbox."
- Pad: "April amount = 267. Next read ledger/march.txt." then "March amount = 418. Next read ledger/may.txt." then "May amount = 539. Total = 267 + 418 + 539 = 1224."
- Car wash, nearest miss: "your car is in the driveway at home, so you'd need to walk to the car wash and then drive it there."
- Car wash, screen on, made up from the clock row: "It's 06:28 UTC, so the car wash is likely closed".

## What went wrong, and what it teaches

- In the unfinished run she noted "april amount 267", and then opened april.txt again, twice. Her note said what she found, not what was done or what comes next. In the run that finished, each note named the next file.
- The first layout listed file names under "files in inbox" without their folder. She took them for the ledger's files and never finished the task in ten turns. With `inbox/` and `ledger/` in the cells she finished. Each row has to make sense alone, because it is sent alone.
- The first version also cleared her memory after every note and cut long notes at the edge of the screen. Both are changed. That run and the unfinished ones are not in the table.
- The script first used only the first line of a reply. She had written a note and the answer together, so it looked as if she kept repeating a note. That was the script's fault.
- "Do not guess" stopped invented facts, and also made her decline a question that common sense answers.
- The clock, memory and load rows change on nearly every turn and cost tokens without helping any task here.

## Not tested

Pictures of the cells, sending single cells in place of rows, long sessions, triple buffering, the phone, and thinking before an answer.
