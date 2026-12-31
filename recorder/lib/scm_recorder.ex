defmodule ScmRecorder do
  @moduledoc """
  Standalone **receive-only** serial recorder (D36).

  This project lives outside `app/`: the replay application keeps its
  no-transport architecture and reviewed dependency set. The recorder is a
  field/bench tool that acquires one bounded serial recording and exports it
  in the shape the existing evidence-admission pipeline accepts
  (`ScmRecord.Capture.import/1` with a `nerveSCM.evidence-map.v1` map).

  Hard properties:

    * **No transmission API.** Nothing in `lib/` can send a byte; the only
      UART calls are enumerate/open/read/close (enforced by a source-scan
      test). The bench transmitter is a separate script under `bench/`.
    * **Device identity by FTDI serial number**, never by `ttyUSB*` name
      alone; zero or multiple matches fail closed.
    * **Exact original bytes** are preserved in `raw.bin`; the export is a
      derived view whose spans must tile the raw file byte-for-byte.
    * **Monotonic microsecond timestamps** (`time_us`, elapsed from session
      start) are the replay time base; UTC is kept separately in
      `receive-log.jsonl` and the manifest, never mixed into `time_us`.
    * **Explicit discontinuities.** A read error or disconnect becomes a
      zero-byte loss (a discontinuity of *unknown quantity* — no byte count
      is invented) marked by a gap record with `context.loss_ref`.
    * **Bounded** duration, raw size, record count and export size; SHA-256
      of raw and export verified by re-reading after write.
    * **Single channel ⇒ direction `unknown`.** One USB UART cannot
      establish request/reply direction; no pairing is claimed.

  Nothing here is authorized for machine connection by existing: G04
  (owner approval + CNC technician review) remains the gate. Bench use with
  the DB9 disconnected from the CNC is the only currently authorized mode.
  """

  @version "0.1.0"

  def version, do: @version

  @doc "Recorder tool identity used in manifests and evidence transforms."
  def tool, do: "scm-recorder"
end
