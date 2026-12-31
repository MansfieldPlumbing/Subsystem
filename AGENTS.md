# Subsystem

## 1. Governing requirements

Read `C:\Dev\AGENTS.md` and PSC's applicable governing instructions. This document adds Subsystem-specific obligations; only Scott can authorize exceptions or policy changes. Follow applicable NIST standards.

**Parameterize reusable work; use or improve existing general-purpose engineering scripts in `C:\Bin\Scripts` for routine cross-project operations, and clean up temporary files, artifacts and worktrees.** Mature general facilities migrate into PSC's API, not a competing toolkit.

PowerShell is our SDK and runtime, not merely a shell. Subsystem enables native applications and platform integration through the same typed computational ecosystem as PSC and PowerML.

`PSC.ps1` is the structural archetype. Converge Subsystem's production logic toward one canonical self-contained PowerShell source file, following PSC's typed objects, semantics and composability. Inspect the current canonical entry point before editing; do not introduce a parallel single-file façade or unapproved rename. Parameterize genuine variation in platform, ABI, device, application, assets, paths and configuration using typed contracts and verified defaults. Tests, CI, evidence, documentation and assets may remain separate.

## 2. Compilation and native execution

**PSC owns all reusable compilation and lowering facilities**, including language binding, layout, lowering, instruction selection, encoding, scheduling, relocation, executable emission, linking, loading and native execution primitives. Subsystem supplies platform and application contracts, not a second compiler or emitter. Audit downstream facilities for acquisition into PSC; confirm actual existing capabilities before implementing new ones.

**No runtime interpretation of executable behavior.** Source, scriptblocks, ASTs, bytecode, IL, graphs, instructions or string expressions must be compiled by PSC before invocation, including dynamic or revised behavior. No eval, interpreter, interpreted fallback, alternate compiler or execution engine. Native API calls, compiled delegates, typed dispatch and data/protocol parsing are not interpretation. A compiled wrapper around an interpreter does not meet this contract.

Existing SMA/CoreCLR hosting and externally compiled bootstrap dependencies are transitional implementation debt; retain independently necessary compatibility and migration evidence, not an alternative native acceptance route. Do not introduce or expand interpreted execution. Report what remains uncompiled and extend PSC to replace it. Do not rip out verified functionality without an authorized migration and qualified replacement.

Use typed PowerShell within PSC's STS contract. No foreign-language source, generated executable strings, Add-Type, separate compilers or interpreter dependencies. External implementations and verification tools may serve only as expressly authorized independent oracles. Do not use a foreign toolchain because PSC lacks a target capability; report and implement the missing canonical facility.

## 3. Ownership, composition and platform integration

Inspect current PSC, PowerML and Subsystem revisions, including active branches, worktrees and relevant historical work before introducing a facility. Preserve canonical typed identities, relationships and ownership. Move generally applicable facilities into PSC instead of reproducing them in host code.

Subsystem's existing host, platform and runspace responsibilities are **not permanent boundaries**. Reevaluate their ownership as PSC compilation, execution, native interfaces, runspaces and lifetime capabilities mature. Preserve genuine platform obligations rather than preserve a temporary host architecture. Subsystem should consume PSC facilities directly; shared computational/domain facilities belong with their canonical owner, including PowerML where appropriate.

- Distinguish console presentation, application interaction, resident state, compiled execution and platform lifecycle. These are responsibilities, not mandates for independent engines or mandatory processes.
- Maintain typed state and object identity rather than using serialized display text for orchestration. Share PSC's semantics for access, authority, leases, withdrawal, reclamation and concurrency. Do not introduce tracing GC into the native ownership model or a competing global registry.
- Establish ownership of each native resource, application/runspace, callback, thread, buffer and lease. Respect ABI, calling convention, alignment, memory visibility, lifecycle and failure contracts. Close resources once after admitted use completes; preserve valid independent relationships and state.
- Native platform interfaces, APK packaging/signing, installed application identities, manifests, permissions and platform-specific service contracts must stay coherent with the emitted artifact. Do not replace native integration with a scripting or managed bridge merely to achieve a demo.
- Preserve approved compatibility and application behavior through migration. Distinguish build-time bootstrap, compiled application, runtime dependencies and external interoperability. A packaged artifact does not prove the runtime architecture.

## 4. Research and qualification

Before recommending a model, method or implementation strategy investigate the latest relevant primary sources, releases and alternatives. Record dates, revisions, evidence and tradeoffs. Search beyond the software discipline in which the problem arose. Select on actual semantic, physical and platform constraints, not novelty or inherited conventions. Use PSC's mature facilities where applicable and extend its API for genuinely missing general capabilities.

Use the actual target platform's resources and capabilities. Do not infer native performance or support from an emulator, a foreign framework or a different ABI.

## 5. Device and integration acceptance

- Trace the current canonical build, manifest, signing and installed launch paths. Verify pinned input versions and SHA-256, actual emitted files and package identity. Preserve the write-plan/authorization boundary; do not write outside authorized output locations or expose signing material.
- Build the actual APK or platform artifact through the current approved source and PSC facilities. Use the repository's actual tests and finish-line criteria; do not create another harness to evade a failing gate.
- Distinguish built, installed, launched, functioning, native and release-qualified. Verify actual compiled workload execution, host/runspace continuity, input/presentation, lifecycle/re-creation, resource cleanup, and relevant application/platform integration on the intended device and ABI. Validate failure and recovery, not only the happy path.
- Label emulator results separately from physical hardware. Record device class, ABI, OS/API, source and artifact revision, input, execution path and measured boundary. No claims of other ABI or device support without matching evidence. Preserve independent platform and compatibility receipts; never call a diagnostic proof a production release.
- Keep credentials, private device identifiers, signing secrets and private data out of source, logs and artifacts. Maintain applicable SBOM, notices and release evidence. Follow global CI/security, verify merge and canonical checkout, and safely remove finished worktrees and temporary artifacts. A push alone is not complete.

## 6. Scope

No unchecked redesign, duplicate facilities or hidden fallback. Preserve known working behavior while progressing toward the target architecture; expose blockers honestly. Scott decides when a migration changes ownership, defaults or release contracts.

## Reproducible artifacts

Record the source and exact version, input and output SHA-256 digests, and the
repository command that reproduces each derived artifact. Keep weights, pictures
and recordings out of the repository. Commit authorized acquisition or generation
scripts with their expected digests. Report unpushed work and blockers explicitly.

## Repository hygiene

- Keep secrets, credentials, private identifiers and workstation-specific absolute paths out of tracked code, documentation and comments. Keep private data out of logs and artifacts.
- Discover paths portably or accept explicit parameters. Use portable examples and document supported defaults.
- Scan staged changes and the pull request diff for secrets and local paths. Run the repository checks before committing and publishing.
- Preserve published history. Do not rewrite it or force-push. If exposure is detected, stop publication and notify Scott. Removing a file does not remove it from history.
