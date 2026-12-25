defmodule ScmRecord.Protocol.Link.Checksum do
  @moduledoc """
  Two documented BCC candidate computations. Neither is selected.

  * NUM 938880 §5.3.1 (printed p. 40): the end-of-message `<BCC>` is "the sum
    modulo 250 of all the bytes between `<DLE>` and the last data byte
    inclusive".
  * Télémécanique UNI-TELWAY reference §6.2 (printed p. 36): "somme modulo
    256".

  Both references count the second `<DLE>` of a doubled escape pair when
  computing the sum (938880 p. 40 remark). No captured frame from this machine
  exists, so the two printed rules are kept as parallel candidates and both
  verdicts are always reported. A frame that matches one of them has *passed a
  printed hypothesis*, not been validated against the actual installation.

  The arithmetic here also serves the two `arithmetic_only` fixture cases:
  a byte sum of 249 leaves the same residue under both moduli (nothing is
  distinguished), while 261 leaves 11 versus 5. These are properties of the
  two printed formulas only; they validate no frame format.
  """

  @doc "Byte sums of the two documented moduli, for a given unsigned sum."
  def residues(unsigned_sum) when is_integer(unsigned_sum) and unsigned_sum >= 0 do
    %{
      sum: unsigned_sum,
      mod_250: rem(unsigned_sum, 250),
      mod_256: rem(unsigned_sum, 256)
    }
  end

  @doc "True when the two candidate moduli disagree for this sum."
  def distinguishing?(%{mod_250: a, mod_256: b}), do: a != b

  @doc "Unsigned sum of every byte in `binary`, escape pairs included as-is."
  def byte_sum(binary) when is_binary(binary) do
    binary |> :binary.bin_to_list() |> Enum.sum()
  end

  @doc """
  Full verdict for a frame-closing byte against the wire bytes the two
  references say to count.

  `summed_wire_bytes` are all raw bytes between the opening `<DLE>` and the
  last data byte inclusive — i.e. the escaped data with each doubled `<DLE>`
  counted twice, exactly as both references describe.
  """
  def verdict(declared_bcc, summed_wire_bytes)
      when is_integer(declared_bcc) and declared_bcc in 0..255 and
             is_binary(summed_wire_bytes) do
    sum = byte_sum(summed_wire_bytes)
    residues = residues(sum)

    %{
      declared: declared_bcc,
      sum: sum,
      mod_250: residues.mod_250,
      mod_256: residues.mod_256,
      pass_mod_250: declared_bcc == residues.mod_250,
      pass_mod_256: declared_bcc == residues.mod_256,
      distinguishes: distinguishing?(residues)
    }
  end
end
