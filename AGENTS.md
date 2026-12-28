- Follow NIST standards.
- Know who we are in PowerShell: it is our SDK and runtime, not a shell.
- Listen to Scott.
- Work is done when it is committed and pushed. Commit and push as you go. A
  file in a chat, a zip or a local folder doesn't count, and Scott doesn't carry
  files between agents.
- Anything built from something else says how: the source and its exact version,
  the SHA-256 of what went in and what came out, and a script in this repository
  that makes it again. A new agent should be able to pull, run one command and
  get the same result.
- Weights, pictures and recordings stay out of the repository. Commit the script
  that fetches or makes them, with the SHA-256 to check.
- If you can't push, say so at once and name what is unpushed. Don't call it
  finished.
