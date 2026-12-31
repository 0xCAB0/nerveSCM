defmodule ScmRecorder.NoTransmitTest do
  use ExUnit.Case, async: true

  @moduledoc """
  The recorder has no transmission API. This guard scans every library
  source for transmit-capable calls and checks that no recorder module
  exports a write-like function. The bench transmitter lives outside lib/
  and is never referenced by the recorder.
  """

  @forbidden [
    ~r/Circuits\.UART\.(write|drain|flush|set_)/,
    ~r/:(serial|gen_tcp|gen_udp|socket)\.send/,
    ~r/\bPort\.open\(/,
    ~r/\bSystem\.cmd\(/,
    ~r/:os\.cmd/
  ]

  test "no library source contains a transmit-capable call" do
    sources = Path.wildcard("lib/**/*.ex")
    assert sources != []

    for path <- sources do
      source = File.read!(path)

      for pattern <- @forbidden do
        refute Regex.match?(pattern, source),
               "#{path} matches forbidden transmit pattern #{inspect(pattern)}"
      end
    end
  end

  test "no recorder transport module exports a write-like function" do
    for module <- [
          ScmRecorder.Transport.UART,
          ScmRecorder.Transport.Handle,
          ScmRecorder.Transport.Synthetic
        ] do
      for name <- [:write, :send, :transmit, :drain, :flush] do
        refute function_exported?(module, name, 1), "#{inspect(module)}.#{name}/1 exists"
        refute function_exported?(module, name, 2), "#{inspect(module)}.#{name}/2 exists"
        refute function_exported?(module, name, 3), "#{inspect(module)}.#{name}/3 exists"
      end
    end
  end

  test "the transport behaviour itself has no write callback" do
    callbacks = ScmRecorder.Transport.behaviour_info(:callbacks)
    names = Enum.map(callbacks, &elem(&1, 0))
    assert Enum.sort(names) == [:close, :enumerate, :open, :read]
  end
end
