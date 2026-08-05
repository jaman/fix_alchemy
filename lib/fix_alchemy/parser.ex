defmodule FixAlchemy.Parser do
  @moduledoc """
  FIX protocol framing and decoding built on binary pattern matching.

  `parse/2` extracts complete messages from a TCP buffer using the declared
  BodyLength (tag 9), returning each message as a zero-copy sub-binary of the
  original wire bytes. Framing is verified against the checksum trailer
  position: a message whose BodyLength does not land on `10=` is treated as
  garbled and skipped, resynchronizing on the next `8=FIX` header, per the FIX
  session protocol's garbled-message rule.

  ## FIX Version Support

  Any begin string starting with `FIX` is accepted: `FIX.4.x`, `FIXT.1.1`
  (the wire begin string for FIX 5.0+), and vendor variants.

  ## Limits

  BodyLength is accepted up to 10 digits, capped at 100MB per message.
  Anything beyond that is treated as garbled data.

  ## Examples

      iex> FixAlchemy.Parser.init()
      iex> {buffer, messages} = FixAlchemy.Parser.parse(data)
      iex> message_map = FixAlchemy.Parser.process_message(Enum.at(messages, 0), spec_name)
  """

  @soh <<1>>
  @trailer_size 7
  @max_header_scan 20
  @max_body_digits 10
  @max_body_length 100_000_000

  @doc """
  Initialize generated parser modules from the session's FIX dictionaries.

  Parses the dictionary XML and generates the modules used for field and
  message type lookups. A FIX 5.0 or later session splits its dictionary in
  two: `:spec_file` is then the FIXT transport dictionary, which defines the
  session layer only, and `:app_spec_file` the application dictionary that
  defines the business messages. Both are generated into one module set, the
  transport dictionary defining the session layer and the application
  dictionary everything else.

  Dictionaries belong to the session that uses them, not to the application, so
  connections to venues speaking different dialects run side by side.

  ## Options
    * `:spec_file` - Path to the FIX dictionary XML. Required.
    * `:app_spec_file` - Path to the application dictionary XML, required
      when `:spec_file` is a FIXT transport dictionary.

  ## Returns
    * `{spec_name, modules}` - Spec name for lookups and generated modules

  ## Raises
    * Raises if no dictionary is configured, if a configured file is missing,
      or if parsing fails

  ## Examples

      iex> {spec_name, modules} = FixAlchemy.Parser.init(spec_file: "FIX44.xml")
      iex> {spec_name, modules} =
      ...>   FixAlchemy.Parser.init(spec_file: "FIXT1.1.xml", app_spec_file: "FIX50SP2.xml")
  """
  @spec init(keyword()) :: {binary(), [module()]}
  def init(opts \\ []) do
    source = spec_source(opts)

    {:ok, modules} = FixAlchemy.Generator.generate(source)

    {FixAlchemy.Generator.spec_name(source), modules}
  end

  defp spec_source(opts) do
    case app_spec_file(opts) do
      nil -> spec_file(opts)
      application -> {spec_file(opts), application}
    end
  end

  defp spec_file(opts) do
    Keyword.get(opts, :spec_file) ||
      raise """
      A session must name its dictionary: Parser.init(spec_file: "path/to/spec.xml").

      Dictionaries are per session, so connections to venues speaking different
      dialects run side by side. There is no application-wide default.
      """
  end

  defp app_spec_file(opts), do: Keyword.get(opts, :app_spec_file)

  @doc """
  Parse FIX message data from a buffer.

  Returns a tuple of `{remaining_buffer, [complete_messages]}`. Messages are
  returned as raw binaries, byte-identical to the wire data. Garbled data is
  skipped. Use `process_message/2` to decode a message and `checksum_valid?/1`
  to validate one.

  ## Examples

      iex> FixAlchemy.Parser.parse(data)
      {"", ["8=FIX.4.4|9=...|10=123|"]}
  """
  @spec parse(binary(), keyword()) :: {binary(), [binary()]}
  def parse(data, _opts \\ []) do
    extract_messages(data, [])
  end

  @doc """
  Validate a framed FIX message against its checksum trailer.

  The checksum is the byte sum modulo 256 of every byte before the `10=`
  trailer, per the FIX specification.
  """
  @spec checksum_valid?(binary()) :: boolean()
  def checksum_valid?(message) when byte_size(message) > @trailer_size do
    body_size = byte_size(message) - @trailer_size

    case message do
      <<body::binary-size(body_size), "10=", d2, d1, d0, @soh>>
      when d2 in ?0..?9 and d1 in ?0..?9 and d0 in ?0..?9 ->
        rem(byte_sum(body), 256) == (d2 - ?0) * 100 + (d1 - ?0) * 10 + (d0 - ?0)

      _ ->
        false
    end
  end

  def checksum_valid?(_message), do: false

  @doc """
  Split a raw FIX message into `{tag, value}` string pairs.

  Tolerant of malformed segments: chunks without a `=` are skipped. Intended
  for fast handlers that read a few raw tags without full spec decoding.

  ## Examples

      iex> FixAlchemy.Parser.split_fields("55=EUR/USD" <> <<1>> <> "270=1.0828" <> <<1>>)
      [{"55", "EUR/USD"}, {"270", "1.0828"}]
  """
  @spec split_fields(binary()) :: [{binary(), binary()}]
  def split_fields(message) do
    message
    |> String.split(@soh, trim: true)
    |> Enum.flat_map(fn field ->
      case String.split(field, "=", parts: 2) do
        [tag, value] -> [{tag, value}]
        _ -> []
      end
    end)
  end

  @doc """
  Extract just the MsgType (tag 35) from a raw FIX message via binary scan.

  Avoids full field decoding — intended for fast routing decisions.
  Returns the msg_type string or nil if not found.

  ## Examples

      iex> FixAlchemy.Parser.extract_msg_type("8=FIX.4.4" <> <<1>> <> "9=5" <> <<1>> <> "35=A" <> <<1>> <> "10=000" <> <<1>>)
      "A"
  """
  @spec extract_msg_type(binary()) :: binary() | nil
  def extract_msg_type(message) do
    pattern = <<@soh, "35=">>

    case :binary.match(message, pattern) do
      {pos, 4} ->
        start = pos + 4
        <<_pre::binary-size(start), rest::binary>> = message

        case :binary.match(rest, @soh) do
          {end_pos, 1} ->
            <<msg_type::binary-size(end_pos), _::binary>> = rest
            msg_type

          :nomatch ->
            nil
        end

      :nomatch ->
        nil
    end
  end

  @doc """
  Convert a raw FIX message to a structured map using generated parsers.

  Uses generated modules from the spec for:
  - Field name resolution (Fields module)
  - Message structure parsing (Messages module)
  - Repeating group handling (Groups module)

  Unknown tags are kept under their tag string (e.g. `"9999"`), known tags
  under their spec-derived atom name.

  ## Parameters
    * `message` - Raw FIX message binary
    * `spec_name` - Spec name from init/1 (e.g., "fix44")

  ## Examples

      iex> Parser.process_message(msg, "fix44")
      %{
        raw: <<...>>,
        msg_type: "X",
        symbol: "EUR/USD",
        no_md_entries: [
          %{md_entry_type: "0", md_entry_px: "1.0828"},
          %{md_entry_type: "1", md_entry_px: "1.0829"}
        ]
      }
  """
  @spec process_message(binary(), binary()) :: map()
  def process_message(message, spec_name) do
    fields_module = get_fields_module(spec_name)
    messages_module = get_messages_module(spec_name)

    fields =
      message
      |> split_message_fields(fields_module)
      |> Enum.map(fn {tag, value} -> {fields_module.tag_to_name(tag), value} end)

    msg_type = Keyword.get(fields, :msg_type)
    all_fields = Map.new([{:raw, message}, {:msg_type, msg_type} | fields])

    case messages_module.parse(msg_type, fields) do
      {:error, _} ->
        all_fields

      parsed_data ->
        Map.merge(all_fields, parsed_data)
    end
  end

  @doc """
  Calculate checksum for a FIX message body.

  Sums raw bytes modulo 256 and returns a 3-digit zero-padded string.
  """
  @spec calculate_checksum(binary()) :: binary()
  def calculate_checksum(msg) do
    msg
    |> byte_sum()
    |> rem(256)
    |> Integer.to_string()
    |> String.pad_leading(3, "0")
  end

  defp byte_sum(binary), do: byte_sum(binary, 0)

  defp byte_sum(<<a, b, c, d, e, f, g, h, rest::binary>>, acc),
    do: byte_sum(rest, acc + a + b + c + d + e + f + g + h)

  defp byte_sum(<<a, rest::binary>>, acc), do: byte_sum(rest, acc + a)
  defp byte_sum(<<>>, acc), do: acc

  @doc """
  Cleanup is no longer needed with generated modules.

  Generated modules are compiled .beam files that persist across sessions.
  This function is kept for backward compatibility but does nothing.
  """
  @spec cleanup(term()) :: :ok
  def cleanup(_spec_name_or_nil \\ nil), do: :ok

  defp extract_messages(data, acc) do
    case parse_one(data) do
      {:ok, message, remaining} ->
        extract_messages(remaining, [message | acc])

      {:skip, remaining} ->
        extract_messages(remaining, acc)

      {:incomplete, buffer} ->
        {buffer, Enum.reverse(acc)}
    end
  end

  defp parse_one(<<"8=FIX", _::binary>> = data) do
    case find_body_length(data) do
      {:ok, header_size, body_length} -> slice_message(data, header_size, body_length)
      :incomplete -> {:incomplete, data}
      :garbled -> resync(data)
    end
  end

  defp parse_one(data), do: resync(data)

  defp find_body_length(data) do
    scan_limit = min(byte_size(data), @max_header_scan)

    case :binary.match(data, <<@soh, "9=">>, scope: {0, scan_limit}) do
      {pos, 3} -> scan_body_digits(data, pos + 3, pos + 3, 0)
      :nomatch when byte_size(data) < @max_header_scan -> :incomplete
      :nomatch -> :garbled
    end
  end

  defp scan_body_digits(_data, start, pos, _acc) when pos - start > @max_body_digits do
    :garbled
  end

  defp scan_body_digits(data, start, pos, acc) do
    case data do
      <<_::binary-size(pos), @soh, _::binary>> when pos > start ->
        if acc <= @max_body_length, do: {:ok, pos + 1, acc}, else: :garbled

      <<_::binary-size(pos), digit, _::binary>> when digit in ?0..?9 ->
        scan_body_digits(data, start, pos + 1, acc * 10 + (digit - ?0))

      <<_::binary-size(pos)>> ->
        :incomplete

      _ ->
        :garbled
    end
  end

  defp slice_message(data, header_size, body_length) do
    total = header_size + body_length + @trailer_size

    cond do
      byte_size(data) < total ->
        {:incomplete, data}

      trailer_at?(data, total) ->
        {:ok, binary_part(data, 0, total), binary_part(data, total, byte_size(data) - total)}

      true ->
        resync(data)
    end
  end

  defp trailer_at?(data, total) do
    binary_part(data, total - @trailer_size, 3) == "10=" and
      binary_part(data, total - 1, 1) == @soh
  end

  defp resync(<<>>), do: {:incomplete, <<>>}

  defp resync(<<_, rest::binary>> = data) do
    case :binary.match(rest, "8=FIX") do
      {pos, _len} ->
        {:skip, binary_part(rest, pos, byte_size(rest) - pos)}

      :nomatch ->
        {:incomplete, header_prefix_tail(data)}
    end
  end

  defp header_prefix_tail(data) do
    size = byte_size(data)

    Enum.find_value(min(size, 4)..1//-1, <<>>, fn keep ->
      tail = binary_part(data, size - keep, keep)
      if String.starts_with?("8=FIX", tail), do: tail
    end)
  end

  defp split_message_fields(message, fields_module) do
    case strict_split(message, fields_module) do
      {:ok, pairs} -> pairs
      :needs_data_aware -> data_aware_split(message, fields_module, nil, [])
    end
  end

  defp strict_split(message, fields_module) do
    message
    |> String.split(@soh, trim: true)
    |> strict_pairs(fields_module, [])
  end

  defp strict_pairs([], _fields_module, acc), do: {:ok, Enum.reverse(acc)}

  defp strict_pairs([segment | rest], fields_module, acc) do
    case :binary.split(segment, "=") do
      [tag, value] ->
        if fields_module.data_tag?(tag) do
          :needs_data_aware
        else
          strict_pairs(rest, fields_module, [{tag, value} | acc])
        end

      [_no_equals] ->
        :needs_data_aware
    end
  end

  defp data_aware_split(<<>>, _fields_module, _previous_value, acc), do: Enum.reverse(acc)

  defp data_aware_split(bin, fields_module, previous_value, acc) do
    {segment, rest} =
      case :binary.split(bin, @soh) do
        [segment, rest] -> {segment, rest}
        [segment] -> {segment, <<>>}
      end

    case :binary.split(segment, "=") do
      [tag, inline_value] ->
        if fields_module.data_tag?(tag) do
          split_data_field(
            %{bin: bin, rest: rest, tag: tag, inline: inline_value},
            fields_module,
            previous_value,
            acc
          )
        else
          data_aware_split(rest, fields_module, inline_value, [{tag, inline_value} | acc])
        end

      [_no_equals] ->
        data_aware_split(rest, fields_module, nil, acc)
    end
  end

  defp split_data_field(field, fields_module, previous_value, acc) do
    %{bin: bin, rest: rest, tag: tag, inline: inline_value} = field

    case slice_data_value(bin, byte_size(tag) + 1, previous_value) do
      {:ok, value, remaining} ->
        data_aware_split(remaining, fields_module, value, [{tag, value} | acc])

      :error ->
        data_aware_split(rest, fields_module, inline_value, [{tag, inline_value} | acc])
    end
  end

  defp slice_data_value(bin, value_offset, previous_value) do
    with {length, ""} when length >= 0 <- Integer.parse(previous_value || ""),
         <<_::binary-size(value_offset), value::binary-size(length), @soh, remaining::binary>> <-
           bin do
      {:ok, value, remaining}
    else
      _no_declared_length -> :error
    end
  end

  defp get_fields_module(spec_name) do
    spec_name
    |> Macro.camelize()
    |> then(&Module.concat([FixAlchemy.Generated, &1, Fields]))
  end

  defp get_messages_module(spec_name) do
    spec_name
    |> Macro.camelize()
    |> then(&Module.concat([FixAlchemy.Generated, &1, Messages]))
  end
end
