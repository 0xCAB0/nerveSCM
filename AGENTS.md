# Agent instructions — SCM Record 132 TV

Start with the root README.md. This is a new, offline-only Elixir project for a
specific woodworking CNC. Treat .private/research as the technical reference,
not as software to execute. The original owner-supplied files and documents
must remain private and outside Git.

## First task

1. Verify the research manifest and read the session, source register and
   FIRST-SPRINT.md. Inspect the manuals and photos cited in the session.
2. Generate flake.lock if absent. Verify the BEAM toolchain and record its
   actual versions. Commit the lock. Never silently update a committed lock.
3. Create the Mix app at app/ if it does not exist. Use the README's commands.
   Do not overwrite an existing app or root README.
4. Implement a small pure replay and decoding library, with ExUnit fixtures
   derived from the supplied synthetic examples. Keep dependencies at zero
   until a concrete need is established.
5. Demonstrate the five fixture cases and the malformed, missing-context,
   chunking, gap and stale-data behavior in FIRST-SPRINT.md. Run formatting,
   compilation and tests. Document exact evidence, assumptions and failures.

## Hard scope boundary

- No live CNC connection, serial port opening, discovery, UART transmission,
  read requests, write commands, PLC or NC changes, or device configuration.
- Do not execute legacy binaries, load the Windows driver, start CNC-related
  network services, or bypass safety mechanisms.
- Do not commit the owner's documents, raw captures, configuration, or Job
  designs. Use only synthetic, explicitly labelled project fixtures.
- Do not select one BCC algorithm, byte order, address, baud rate or live
  machine state as confirmed merely because a manual or screenshot suggests it.
- Do not build a replacement control panel or production deployment in this
  sprint. A later local read-only viewer must remain clearly marked as replay.

Keep domain logic independent of Phoenix, UART and OS-specific code. Prove
behavior with deterministic tests. Log the evidence and unresolved hypotheses
without confidential data. Report anything you could not verify rather than
assuming success. Hardware work requires a separately approved plan and a
qualified CNC engineer's validation.
