defmodule ScmRecord.Replay.Pairing do
  @moduledoc """
  Capture-level resolution of recorded request/reply pairs (review finding
  V2 / task S03).

  A context label never proves that one reply answers one request. For a
  reply record carrying `request_ref`, the resolver looks for a compatible
  request **earlier in the same stream** (one stream is one communication
  session) and rejects the reference unless all of the following hold:

    * the referenced record exists, is not itself a reply, and has the
      request role (`"role" => "request"` is required for recorded data);
    * neither endpoint is a gap marker and the request carries bytes (V10):
      a gap is not a message, so it can be neither the request nor the reply
      of a pair. A `request_ref` written on a gap is rejected explicitly
      (`{:reference_on_gap, id}`) and never consumes the referenced request;
      an empty request payload is rejected (`{:empty_request_payload, ref}`);
    * it precedes the reply in capture order and has not answered another
      reply (no reused request);
    * both records have the same origin and known, opposite directions; for
      recorded data both directions must be `measured`, not `inferred`;
    * the request declares a service and an object (`family_decimal`) and the
      reply's own declarations, where present, agree with them;
    * no recording gap of any direction lies between request and reply;
    * when the request is link-layer evidence, its bytes parse in isolation
      into eligible frames only (`ScmRecord.Protocol.Link.frame_eligible?/1`):
      damaged, incomplete or noise bytes are not structural evidence.

  No transaction rules beyond these are invented: the wire has not been
  observed yet. The result is per reply record id:

      "reply-1" => {:ok, "req-1"} | {:error, reason}

  and `ScmRecord.Replay.decode_events/1` uses it to decide whether a reply
  is correlated, merely annotated, or uncorrelated. An illustrative fixture
  (`example` on a derived or synthetic record) is a separate kind of
  evidence and never passes through this resolver.

  **Structural, not semantic** (follow-up review of 1d5a01c): a resolved
  pair is a *candidate* pairing — two compatible declarations in one
  uninterrupted session — not a decoded request proven to match its
  response. For actual observations the outcome stays structural until the
  format-specific export, channel assignment, time basis, request identity
  and transaction rule are independently supported (S07–S09). Field
  qualification is a separate decision; records excluded at admission
  (`ScmRecord.Capture.Qualification`) never reach this resolver as
  qualified evidence.
  """

  alias ScmRecord.Protocol.Link
  alias ScmRecord.Replay.Record

  @opposite %{pc_to_cnc: :cnc_to_pc, cnc_to_pc: :pc_to_cnc}
  @non_structural [:incomplete, :malformed, :oversized, :noise]

  @doc "Public resolution map: reply record id to `{:ok, request_id}` or `{:error, reason}`."
  def resolve(records) do
    Map.new(resolution(records), fn {id, outcome} ->
      case outcome do
        {:ok, request_id, _inherited} -> {id, {:ok, request_id}}
        {:error, reason} -> {id, {:error, reason}}
      end
    end)
  end

  @doc """
  Full resolution, including the request's service/object declarations that a
  reply context may inherit once the pairing is accepted.
  """
  def resolution(records) when is_list(records) do
    indexed = Enum.with_index(records)
    by_id = Map.new(indexed, fn {record, index} -> {record.source_id, index} end)

    {results, _used} =
      Enum.reduce(indexed, {%{}, MapSet.new()}, fn {record, index}, {acc, used} ->
        case reference(record) do
          nil ->
            # V10: a gap is not a message. A reply reference written on one
            # is rejected explicitly and never consumes the referenced
            # request in the resolution pass.
            case record do
              %Record{gap: true, context: %{"request_ref" => ref}}
              when is_binary(ref) and ref != "" ->
                {Map.put(acc, record.source_id, {:error, {:reference_on_gap, record.source_id}}),
                 used}

              _ ->
                {acc, used}
            end

          ref ->
            case evaluate(record, index, ref, records, by_id, used) do
              {:ok, request_id, inherited} ->
                {Map.put(acc, record.source_id, {:ok, request_id, inherited}),
                 MapSet.put(used, request_id)}

              {:error, reason} ->
                {Map.put(acc, record.source_id, {:error, reason}), used}
            end
        end
      end)

    results
  end

  # A reference is an application reply's `request_ref`. An `example` label on
  # non-recorded data is a documented manual pair and bypasses the resolver.
  # A gap marker is never a reply (V10); references on gaps are handled in
  # `resolution/1` as explicit rejections.
  defp reference(%Record{gap: true}), do: nil

  defp reference(%Record{layer: :application, context: context} = record) do
    example? = match?(%{"example" => example} when is_binary(example), context)

    case context do
      %{"request_ref" => ref} when is_binary(ref) and ref != "" ->
        if example? and record.origin != :recorded, do: nil, else: ref

      _ ->
        nil
    end
  end

  defp reference(_record), do: nil

  defp evaluate(reply, index, ref, records, by_id, used) do
    with {:ok, request_index} <- fetch_request_index(by_id, ref),
         :ok <- check_precedes(request_index, index, ref),
         request = Enum.at(records, request_index),
         :ok <- check_not_reused(used, ref),
         :ok <- check_request_shape(request, ref),
         :ok <- check_origin(request, reply, ref),
         :ok <- check_direction(request, reply, ref),
         :ok <- check_continuity(records, request_index, index, ref),
         :ok <- check_link_structure(request, ref),
         {:ok, inherited} <- check_compatibility(request, reply, ref) do
      {:ok, ref, inherited}
    end
  end

  defp fetch_request_index(by_id, ref) do
    case Map.fetch(by_id, ref) do
      {:ok, index} -> {:ok, index}
      :error -> {:error, {:missing_request, ref}}
    end
  end

  defp check_precedes(request_index, reply_index, _ref) when request_index < reply_index, do: :ok
  defp check_precedes(_request_index, _reply_index, ref), do: {:error, {:future_request, ref}}

  defp check_not_reused(used, ref) do
    if MapSet.member?(used, ref), do: {:error, {:reused_request, ref}}, else: :ok
  end

  # The referenced record must be a request, not another reply, not a gap
  # marker, and it must carry bytes (V10).
  defp check_request_shape(%Record{gap: true}, ref),
    do: {:error, {:gap_request_endpoint, ref}}

  defp check_request_shape(%Record{payload: <<>>}, ref),
    do: {:error, {:empty_request_payload, ref}}

  defp check_request_shape(%Record{} = request, ref) do
    role = request.context["role"]

    cond do
      reference(request) != nil ->
        {:error, {:ambiguous_reference, ref}}

      role not in [nil, "request"] ->
        {:error, {:request_role_invalid, ref, role}}

      request.origin == :recorded and role != "request" ->
        {:error, {:request_role_not_declared, ref}}

      true ->
        :ok
    end
  end

  defp check_origin(%Record{origin: same}, %Record{origin: same}, _ref), do: :ok

  defp check_origin(%Record{origin: a}, %Record{origin: b}, ref),
    do: {:error, {:origin_mismatch, ref, a, b}}

  defp check_direction(request, reply, ref) do
    known? = fn record -> Map.has_key?(@opposite, record.direction) end

    evidenced? = fn
      %Record{origin: :recorded, direction_basis: :measured} -> true
      %Record{origin: :recorded} -> false
      _record -> true
    end

    if known?.(request) and known?.(reply) and @opposite[request.direction] == reply.direction and
         evidenced?.(request) and evidenced?.(reply),
       do: :ok,
       else: {:error, {:direction_not_evidenced, ref}}
  end

  # Any gap record between the two breaks continuity of the pairing.
  defp check_continuity(records, request_index, reply_index, ref) do
    between = Enum.slice(records, request_index + 1, reply_index - request_index - 1)

    case Enum.find(between, & &1.gap) do
      nil -> :ok
      gap -> {:error, {:cross_gap_reference, ref, gap.source_id}}
    end
  end

  # Link-layer request evidence must be structurally sound in isolation.
  defp check_link_structure(%Record{layer: :link} = request, ref) do
    parser = Link.init(direction: request.direction)
    {events, parser} = Link.push(parser, request.payload)
    {trailing, _parser} = Link.finalize(parser)
    events = events ++ trailing

    frames = Enum.filter(events, &(&1.kind == :frame))

    if frames != [] and Enum.all?(frames, &Link.frame_eligible?/1) and
         not Enum.any?(events, &(&1.kind in @non_structural)),
       do: :ok,
       else: {:error, {:link_structure_failed, ref}}
  end

  defp check_link_structure(_request, _ref), do: :ok

  # Service and object must agree. Recorded requests must declare both; a
  # reply that declares less inherits the request's declarations.
  defp check_compatibility(request, reply, ref) do
    request_context = request.context
    reply_context = reply.context
    service = request_context["service"]
    family = request_context["family_decimal"]

    declared? = is_binary(service) and String.trim(service) != "" and is_integer(family)

    cond do
      request.origin == :recorded and not declared? ->
        {:error, {:request_object_not_declared, ref}}

      not declared? and request.origin != :recorded ->
        {:ok, %{}}

      incompatible?(reply_context, "service", service) ->
        {:error, {:service_mismatch, ref}}

      incompatible?(reply_context, "family_decimal", family) ->
        {:error, {:object_mismatch, ref}}

      true ->
        {:ok, %{"service" => service, "family_decimal" => family}}
    end
  end

  defp incompatible?(context, key, value) do
    case Map.fetch(context, key) do
      {:ok, declared} -> declared != value
      :error -> false
    end
  end
end
