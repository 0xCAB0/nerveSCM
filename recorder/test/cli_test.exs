defmodule ScmRecorder.CLITest do
  use ExUnit.Case, async: true

  alias ScmRecorder.CLI

  test "hardware recordings default to bench-only provenance (D37 P1)" do
    assert {:ok, config} = CLI.build_config(out: "/tmp/opencode/x")
    assert config.scope == "bench-recording"
    assert config.source_label =~ "DB9 disconnected from CNC"
    assert config.source_label =~ "not machine evidence"
    assert config.plan_ref == nil
    assert config.transport == ScmRecorder.Transport.UART
  end

  test "field provenance requires an approved plan reference" do
    assert {:error, :field_requires_approved_plan_ref} =
             CLI.build_config(out: "/tmp/opencode/x", field: true)

    assert {:error, :field_requires_approved_plan_ref} =
             CLI.build_config(out: "/tmp/opencode/x", field: true, plan_ref: "  ")
  end

  test "field mode with a plan reference records the claim explicitly" do
    assert {:ok, config} =
             CLI.build_config(
               out: "/tmp/opencode/x",
               field: true,
               plan_ref: "G04-2026-12-31-approved"
             )

    assert config.scope == "field-recording"
    assert config.plan_ref == "G04-2026-12-31-approved"
    assert config.source_label =~ "under approved plan G04-2026-12-31-approved"
    assert config.source_label =~ "direction unknown"
  end

  test "field mode is incompatible with the synthetic transport" do
    assert {:error, :field_mode_incompatible_with_synthetic} =
             CLI.build_config(out: "/tmp/opencode/x", field: true, plan_ref: "p", synthetic: true)
  end

  test "synthetic demo keeps its synthetic provenance" do
    assert {:ok, config} = CLI.build_config(out: "/tmp/opencode/x", synthetic: true)
    assert config.scope == "synthetic-bench-demo"
    assert config.source_label =~ "not machine evidence"
    assert config.transport == ScmRecorder.Transport.Synthetic
  end

  test "--out is required" do
    assert {:error, :out_required} = CLI.build_config([])
  end
end
