defmodule FixAlchemy.Client do
  @moduledoc """
  GenServer-based FIX protocol client for establishing and managing FIX sessions.

  Handles connection lifecycle, login, heartbeat management, and message routing.

  ## Examples

      {:ok, client} = FixAlchemy.Client.start_link(
        host: "fixdemo.fxcorporate.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_sub_id: "DEMO"
      )

      FixAlchemy.Client.subscribe_market_data(client, ["EUR/USD", "GBP/USD"])
  """

  use GenServer
  require Logger

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  alias FixAlchemy.Parser

  use FixAlchemy.FixHelpers,
    spec_path: Path.join([File.cwd!(), "..", "FIXFXCM10.xml"]) |> Path.expand()

  @enforce_keys [:host, :port, :username, :sender_comp_id]
  defstruct [
    :connection_id,
    :session_type,
    :host,
    :port,
    :username,
    :password,
    :sender_comp_id,
    :target_sub_id,
    :socket,
    :seq,
    :account,
    :collateral,
    :buffer,
    :last_received,
    :instruments,
    :spec_name,
    :spec_modules,
    :positions,
    :orders,
    :pubsub_module,
    :pubsub_topic,
    fix_version: "FIX.4.4",
    heartbeat_interval: 30,
    reset_seq_number: "Y",
    target_comp_id: "FXCM",
    process_name: "",
    user_on_login: false,
    logged_in: false,
    market_data_updates: 0,
    rejected_message_types: MapSet.new(),
    pending_subscriptions: []
  ]

  @type t :: %__MODULE__{}

  @doc """
  Start a FIX client connection.

  ## Options

    * `:host` - Server hostname (required)
    * `:port` - Server port (required)
    * `:username` - FIX username (required)
    * `:sender_comp_id` - Sender component ID (required)
    * `:password` - FIX password (optional)
    * `:target_sub_id` - Target sub ID (optional)
    * `:target_comp_id` - Target component ID (default: "FXCM")
    * `:fix_version` - FIX version string (default: "FIX.4.4")
    * `:heartbeat_interval` - Heartbeat interval in seconds (default: 30)
    * `:reset_seq_number` - Reset sequence on login (default: "Y")
    * `:user_on_login` - Send username/password in logon message (default: false)
    * `:process_name` - Process name for registration (default: sender_comp_id)
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_type = Keyword.get(opts, :session_type, :trading)
    name = {:via, Registry, {FixAlchemy.Registry, {connection_id, session_type}}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Stop a FIX client connection gracefully.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(connection_id) when is_binary(connection_id) do
    case Registry.lookup(FixAlchemy.Registry, connection_id) do
      [{pid, _}] -> GenServer.stop(pid)
      [] -> :ok
    end
  end

  def stop(pid) when is_pid(pid) do
    GenServer.stop(pid)
  end

  @impl true
  def init(opts) do
    {spec_name, spec_modules} = Parser.init(opts)

    host = Keyword.get(opts, :host) |> to_charlist()
    port = Keyword.get(opts, :port)

    {:ok, seq_agent} = Agent.start_link(fn -> 1 end)
    seq_fn = fn -> Agent.get_and_update(seq_agent, fn i -> {i, i + 1} end) end

    # Remove non-struct keys before building struct
    struct_opts = Keyword.drop(opts, [:spec_file])

    case :gen_tcp.connect(host, port, [:binary, active: :once]) do
      {:ok, socket} ->
        session_type = Keyword.get(opts, :session_type, :trading)

        base_state = struct!(__MODULE__, struct_opts)

        state = %{
          base_state
          | buffer: <<>>,
            socket: socket,
            seq: seq_fn,
            session_type: session_type,
            spec_name: spec_name,
            spec_modules: spec_modules,
            last_received: System.system_time(:second),
            logged_in: false,
            instruments: %{},
            positions: %{},
            orders: %{},
            market_data_updates: 0
        }

        Logger.info("TCP connected to #{opts[:host]}:#{opts[:port]} [#{session_type}]",
          source: state.process_name
        )

        send(self(), :login)
        {:ok, state}

      {:error, reason} ->
        Logger.error("Failed to connect: #{inspect(reason)}")
        {:stop, {:connection_failed, reason}}
    end
  end

  @impl true
  def terminate(_reason, state) do
    if state.socket do
      :gen_tcp.close(state.socket)
    end

    :ok
  end

  @impl true
  def handle_info(:login, %{user_on_login: false} = state) do
    Logger.info("Logging in", source: state.process_name)

    send_message(state, "A", [
      {98, 0},
      {108, state.heartbeat_interval},
      {141, state.reset_seq_number}
    ])

    {:noreply, state}
  end

  def handle_info(:login, %{user_on_login: true} = state) do
    Logger.info("Logging in with credentials", source: state.process_name)

    send_message(state, "A", [
      {98, 0},
      {108, state.heartbeat_interval},
      {141, state.reset_seq_number},
      {553, state.username},
      {554, state.password}
    ])

    {:noreply, state}
  end

  def handle_info({:subscribe_market_data, instruments, pubsub_module, pubsub_topic}, state) do
    new_state = %{state | pubsub_module: pubsub_module, pubsub_topic: pubsub_topic}

    if state.logged_in do
      no_symbols = length(instruments)
      symbols = Enum.map(instruments, &{55, &1})

      send_message(
        state,
        "V",
        [
          {262, "md_#{no_symbols}"},
          {263, "1"},
          {264, "1"},
          {265, "1"},
          {267, "2"},
          {269, "0"},
          {269, "1"},
          {146, "#{no_symbols}"}
        ] ++ symbols
      )

      {:noreply, new_state}
    else
      Logger.warning("Cannot subscribe to market data - not logged in yet, adding to pending list",
        source: state.process_name
      )

      pending = new_state.pending_subscriptions ++ instruments
      {:noreply, %{new_state | pending_subscriptions: pending}}
    end
  end

  def handle_info({:unsubscribe_market_data, instruments}, state) do
    Enum.each(instruments, fn instrument ->
      send_message(state, "V", [
        {262, "md_#{instrument}"},
        {263, "2"},
        {264, "1"},
        {265, "1"},
        {267, "2"},
        {269, "0"},
        {269, "1"},
        {146, "1"},
        {55, instrument}
      ])
    end)

    {:noreply, state}
  end

  def handle_info({:tcp, socket, msg}, state) do
    raw_data = state.buffer <> msg
    {buff, messages} = Parser.parse(raw_data)

    #    if messages != [] do
    #      Logger.debug("Parsed #{length(messages)} message(s) from buffer", source: state.process_name)
    #    end

    state =
      messages
      |> Enum.reduce(state, fn msg, state ->
        parsed = Parser.process_message(msg, state.spec_name)
        _msg_type = Map.get(parsed, :msg_type, "?")

        _msg_readable = String.replace(msg, <<1>>, "|")

        handle_message(parsed, state)
      end)

    state = %{state | buffer: buff}
    :inet.setopts(socket, active: :once)
    {:noreply, state}
  end

  def handle_info({:tcp_closed, _socket}, state) do
    Logger.error("Connection closed", source: state.process_name)
    {:noreply, state}
  end

  def handle_info({:tcp_error, _socket, reason}, state) do
    Logger.error("TCP error: #{inspect(reason)}", source: state.process_name)
    {:noreply, state}
  end

  def handle_info(:heartbeat, state) do
    current_time = System.system_time(:second)

    if current_time - state.last_received > state.heartbeat_interval do
      send_heartbeat(state)
    end

    {:noreply, state}
  end

  def handle_info(:logout, state) do
    send_message(state, "5", [])
    :gen_tcp.close(state.socket)
    {:stop, :normal, state}
  end

  def handle_info(:refresh_positions, state) do
    GenServer.cast(self(), :request_positions)
    {:noreply, state}
  end

  def handle_info(_info, state) do
    {:noreply, state}
  end

  defp handle_message(msg, state) when is_map(msg) do
    msg_type = Map.get(msg, :msg_type)
    handle_typed_message(msg_type, msg, state)
  end

  defp handle_typed_message("A", _msg, %{user_on_login: false} = state) do
    Logger.info("Logon accepted, sending UserRequest", source: state.process_name)

    send_message(state, "BE", [
      {553, state.username},
      {554, state.password},
      {923, "1"},
      {924, "1"}
    ])

    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("A", _msg, %{user_on_login: true} = state) do
    cond do
      MapSet.member?(state.rejected_message_types, "BB") ->
        Logger.info("Logon accepted, CollateralReport unsupported - marking as logged in",
          source: state.process_name
        )

        state
        |> Map.put(:logged_in, true)
        |> Map.put(:last_received, System.system_time(:second))
        |> process_pending_subscriptions()

      state.account && state.account != "" ->
        Logger.info("Logon accepted, using configured account: #{state.account}",
          source: state.process_name
        )

        state
        |> Map.put(:logged_in, true)
        |> Map.put(:last_received, System.system_time(:second))
        |> process_pending_subscriptions()

      true ->
        Logger.info("Logon accepted, requesting collateral report", source: state.process_name)
        send_message(state, "BB", [{263, "1"}, {909, "3"}])
        %{state | last_received: System.system_time(:second)}
    end
  end

  defp handle_typed_message("BF", _msg, state) do
    cond do
      MapSet.member?(state.rejected_message_types, "BB") ->
        Logger.info(
          "User request acknowledged, CollateralReport unsupported - marking as logged in",
          source: state.process_name
        )

        state
        |> Map.put(:logged_in, true)
        |> Map.put(:last_received, System.system_time(:second))
        |> process_pending_subscriptions()

      state.account && state.account != "" ->
        Logger.info("User request acknowledged, using configured account: #{state.account}",
          source: state.process_name
        )

        state
        |> Map.put(:logged_in, true)
        |> Map.put(:last_received, System.system_time(:second))
        |> process_pending_subscriptions()

      true ->
        Logger.info("User request acknowledged, requesting collateral report",
          source: state.process_name
        )

        send_message(state, "BB", [{263, "1"}, {909, "3"}])
        %{state | last_received: System.system_time(:second)}
    end
  end

  defp handle_typed_message("BG", msg, state) do
    Logger.info("Collateral report received - fully logged in", source: state.process_name)
    collateral = Map.delete(msg, :raw)

    #    Logger.debug("BG message keys: #{inspect(Map.keys(collateral))}")
    #    Logger.debug("BG collateral data: #{inspect(collateral)}")

    Logger.info("Requesting positions and orders", source: state.process_name)

    pos_req_id = "pos_#{System.system_time(:millisecond)}"
    today = DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601(:basic)

    send_message(state, "AN", [
      {710, pos_req_id},
      {724, "0"},
      {263, "1"},
      {1, state.account},
      {60, timestamp()},
      {581, "1"},
      {715, today}
    ])

    ord_req_id = "orders_#{System.system_time(:millisecond)}"

    send_message(state, "AF", [
      {584, ord_req_id},
      {585, "7"}
    ])

    state
    |> Map.put(:logged_in, true)
    |> Map.put(:collateral, collateral)
    |> Map.put(:last_received, System.system_time(:second))
    |> process_pending_subscriptions()
  end

  defp handle_typed_message("BA", msg, state) do
    Logger.info("CollateralReport (BA) received", source: state.process_name)
    #    Logger.debug("BA message keys: #{inspect(Map.keys(msg))}")
    #    Logger.debug("BA message data: #{inspect(msg)}")

    account = Map.get(msg, :account)
    Logger.debug("Extracted account from BA: #{inspect(account)}")

    collateral = Map.delete(msg, :raw)
    Logger.debug("Storing collateral from BA message")

    %{
      state
      | last_received: System.system_time(:second),
        account: account,
        collateral: collateral
    }
  end

  defp handle_typed_message("y", msg, state) do
    instruments =
      extract_instruments_from_msg(msg)
      |> Enum.into(%{}, fn {k, _v} -> {k, %{}} end)

    %{state | instruments: instruments, last_received: System.system_time(:second)}
  end

  defp handle_typed_message("h", msg, state) do
    Logger.debug("Trading session status: #{inspect(msg)}", source: state.process_name)
    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("W", _msg, state) do
    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message(hb, _msg, state) when hb in ["0", "1"] do
    send_heartbeat(state)
    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("3", msg, state) do
    ref_msg_type = Map.get(msg, :ref_msg_type)
    ref_seq_num = Map.get(msg, :ref_seq_num)
    text = Map.get(msg, :text)
    session_reject_reason = Map.get(msg, :session_reject_reason)

    Logger.error(
      "Message rejected by server: type=#{ref_msg_type}, seq=#{ref_seq_num}, reason=#{text} (code: #{session_reject_reason})",
      source: state.process_name
    )

    new_state =
      if session_reject_reason == "1" and ref_msg_type do
        Logger.warning("Message type #{ref_msg_type} not supported by server, will not retry",
          source: state.process_name
        )

        %{state | rejected_message_types: MapSet.put(state.rejected_message_types, ref_msg_type)}
      else
        state
      end

    %{new_state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("X", message, state) do
    raw = Map.get(message, :raw)

    fields =
      raw
      |> String.split(<<1>>)
      |> Enum.map(&String.split(&1, "=", parts: 2))
      |> Enum.filter(&match?([_, _], &1))
      |> Enum.map(fn [tag, value] -> {tag, value} end)

    data = %{
      sym: Map.get(message, :symbol, ""),
      date: Map.get(message, :md_entry_date, ""),
      time: Map.get(message, :md_entry_time, ""),
      bid: "",
      ask: ""
    }

    data =
      fields
      |> Enum.reduce({data, nil}, fn
        {"269", "0"}, {acc, _} -> {acc, :bid}
        {"269", "1"}, {acc, _} -> {acc, :ask}
        {"270", price}, {acc, :bid} -> {%{acc | bid: price}, nil}
        {"270", price}, {acc, :ask} -> {%{acc | ask: price}, nil}
        _, state -> state
      end)
      |> elem(0)

    instruments = Map.put(state.instruments, data.sym, data)

    if state.pubsub_module && data.sym != "" do
      Phoenix.PubSub.broadcast(
        state.pubsub_module,
        "instruments:#{state.connection_id}:#{data.sym}",
        {:market_data_update, state.connection_id, data.sym, data}
      )
    end

    %{state | instruments: instruments, last_received: System.system_time(:second)}
  end

  defp handle_typed_message("8", msg, state) do
    order = Map.delete(msg, :raw)
    order_id = Map.get(msg, :cl_ord_id) || Map.get(msg, :order_id)
    ord_status = Map.get(msg, :ord_status)
    exec_type = Map.get(msg, :exec_type)
    symbol = Map.get(msg, :symbol)
    leaves_qty = Map.get(msg, :leaves_qty, "0")

    is_active_order = leaves_qty != "0" && ord_status not in ["2", "4", "7", "8", "C"]

    orders =
      if order_id do
        if is_active_order,
          do: Map.put(state.orders, order_id, order),
          else: Map.delete(state.orders, order_id)
      else
        state.orders
      end

    mass_status_req_id = Map.get(msg, :mass_status_req_id)
    is_status_report = exec_type == "I" || mass_status_req_id != nil

    positions =
      if symbol && ord_status in ["1", "2"] && !is_status_report do
        side = Map.get(msg, :side)
        cum_qty = Map.get(msg, :cum_qty) || Map.get(msg, :last_qty) || "0"
        avg_px = Map.get(msg, :avg_px) || Map.get(msg, :last_px)

        fxcm_pos_id = Map.get(msg, :fxcm_pos_id)
        position_id = fxcm_pos_id || "#{symbol}_#{if side == "1", do: "long", else: "short"}"

        fxcm_ord_type = Map.get(msg, :fxcm_ord_type)
        current_position = Map.get(state.positions, position_id)

        remaining_qty =
          if current_position && fxcm_ord_type == "CM" do
            case {Integer.parse(Map.get(current_position, :size, "0")), Integer.parse(cum_qty)} do
              {{current, _}, {closed, _}} -> "#{max(0, current - closed)}"
              _ -> "0"
            end
          else
            cum_qty
          end

        Logger.info(
          "ExecutionReport: symbol=#{symbol}, status=#{ord_status}, type=#{exec_type}, pos_id=#{position_id}, qty=#{cum_qty}, remaining=#{remaining_qty}, side=#{side}",
          source: state.process_name
        )

        if remaining_qty == "0" do
          Logger.info("Position closed via ExecutionReport: #{position_id}",
            source: state.process_name
          )

          Map.delete(state.positions, position_id)
        else
          pos_side = if side == "1", do: :buy, else: :sell

          updated_pos = %{
            symbol: symbol,
            size: remaining_qty,
            side: pos_side,
            avg_price: avg_px,
            position_id: position_id,
            order_id: order_id,
            last_update: DateTime.utc_now(),
            data: order
          }

          Logger.info(
            "Position updated: #{position_id} #{symbol} #{pos_side} #{remaining_qty} @ #{avg_px}. Total: #{map_size(state.positions) + 1}",
            source: state.process_name
          )

          Map.put(state.positions, position_id, updated_pos)
        end
      else
        state.positions
      end

    if state.pubsub_module && state.pubsub_topic && positions != state.positions do
      Phoenix.PubSub.broadcast(
        state.pubsub_module,
        "position_raw:#{state.connection_id}",
        {:position_update, positions}
      )
    end

    %{state | orders: orders, positions: positions, last_received: System.system_time(:second)}
  end

  defp handle_typed_message("9", msg, state) do
    cl_ord_id = Map.get(msg, :cl_ord_id)
    orig_cl_ord_id = Map.get(msg, :orig_cl_ord_id)
    cxl_rej_reason = Map.get(msg, :cxl_rej_reason)
    text = Map.get(msg, :text)

    Logger.warning(
      "OrderCancelReject: order=#{orig_cl_ord_id || cl_ord_id}, reason=#{cxl_rej_reason}, text='#{text}'",
      source: state.process_name
    )

    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("j", msg, state) do
    ref_seq_num = Map.get(msg, :ref_seq_num)
    ref_msg_type = Map.get(msg, :ref_msg_type)
    business_reject_reason = Map.get(msg, :business_reject_reason)
    text = Map.get(msg, :text)

    Logger.error(
      "BusinessMessageReject: seq=#{ref_seq_num}, type=#{ref_msg_type}, reason=#{business_reject_reason}, text='#{text}'",
      source: state.process_name
    )

    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("AO", msg, state) do
    text = Map.get(msg, :text)
    tot_num_reports = Map.get(msg, :tot_num_reports, "0")

    Logger.debug("RequestForPositionsAck received: #{tot_num_reports} positions, text='#{text}'",
      source: state.process_name
    )

    %{state | last_received: System.system_time(:second)}
  end

  defp handle_typed_message("AP", msg, state) do
    position = Map.delete(msg, :raw)
    raw = Map.get(msg, :raw)

    fields =
      raw
      |> String.split(<<1>>)
      |> Enum.map(&String.split(&1, "=", parts: 2))
      |> Enum.filter(&match?([_, _], &1))
      |> Enum.map(fn [tag, value] -> {tag, value} end)

    symbol = Map.get(msg, :symbol)

    pos_id =
      Enum.find_value(fields, fn
        {"9041", val} -> val
        _ -> nil
      end) ||
        Enum.find_value(fields, fn
          {"721", val} -> val
          _ -> nil
        end)

    long_qty =
      Enum.find_value(fields, fn
        {"704", val} -> val
        _ -> nil
      end)

    short_qty =
      Enum.find_value(fields, fn
        {"705", val} -> val
        _ -> nil
      end)

    close_cl_ord_id = Map.get(msg, :fxcm_close_cl_ord_id)
    pos_req_type = Map.get(msg, :pos_req_type)

    qty = long_qty || short_qty || "0"
    side = if long_qty, do: :buy, else: :sell

    Logger.info(
      "PositionReport: symbol=#{symbol}, pos_id=#{pos_id}, #{side} #{qty}, req_type=#{inspect(pos_req_type)}",
      source: state.process_name
    )

    close_pnl = Map.get(msg, :fxcm_pos_close_pnl)

    positions =
      cond do
        !pos_id ->
          Logger.warning("PositionReport missing pos_id, not storing", source: state.process_name)
          state.positions

        close_cl_ord_id || close_pnl ->
          Logger.info("Position closed via PositionReport (close indicators present): #{pos_id}",
            source: state.process_name
          )

          Map.delete(state.positions, pos_id)

        pos_req_type == "1" ->
          Logger.debug("Skipping trade report (not a position snapshot): #{pos_id}",
            source: state.process_name
          )

          state.positions

        qty == "0" ->
          Logger.info("Position closed via PositionReport (qty=0): #{pos_id}",
            source: state.process_name
          )

          Map.delete(state.positions, pos_id)

        true ->
          pos_data = %{
            symbol: symbol,
            size: qty,
            side: side,
            avg_price: Map.get(msg, :settlement_price) || Map.get(msg, :settl_price),
            unrealized_pl: Map.get(msg, :settl_curr_amt),
            position_id: pos_id,
            order_id: Map.get(msg, :order_id),
            last_update: DateTime.utc_now(),
            data: position
          }

          #        Logger.info("Stored position: #{pos_id} #{symbol} #{side} #{qty}. Total: #{map_size(state.positions) + 1}", source: state.process_name)
          Map.put(state.positions, pos_id, pos_data)
      end

    if state.pubsub_module && state.pubsub_topic && positions != state.positions do
      Phoenix.PubSub.broadcast(
        state.pubsub_module,
        "position_raw:#{state.connection_id}",
        {:position_update, positions}
      )
    end

    %{state | positions: positions, last_received: System.system_time(:second)}
  end

  defp handle_typed_message(msg_type, msg, state) do
    Logger.warning(
      "Unhandled message type '#{msg_type}': #{inspect(Map.take(msg, [:msg_type, :symbol, :cl_ord_id, :text]))}",
      source: state.process_name
    )

    %{state | last_received: System.system_time(:second)}
  end

  defp extract_instruments_from_msg(msg) do
    case Map.get(msg, :symbol) do
      nil -> %{}
      symbol -> %{symbol => []}
    end
  end

  defp send_message(state, msg_type, fields) do
    if MapSet.member?(state.rejected_message_types, msg_type) do
      Logger.debug("Skipping send of #{msg_type} - message type rejected by server",
        source: state.process_name
      )

      :ok
    else
      msg =
        ([
           {35, msg_type},
           {34, state.seq.()},
           {49, state.sender_comp_id},
           {52, timestamp()},
           {56, state.target_comp_id},
           {57, state.target_sub_id}
         ] ++ fields)
        |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
        |> Enum.join(<<1>>)

      msg = <<1>> <> msg
      length = String.length(msg)
      msg = "8=#{state.fix_version}" <> <<1>> <> "9=#{length}" <> msg <> <<1>>

      checksum = Parser.calculate_checksum(msg)
      full_msg = msg <> "10=#{checksum}" <> <<1>>

      _msg_readable = String.replace(full_msg, <<1>>, "|")

      :gen_tcp.send(state.socket, full_msg)
    end
  end

  defp send_heartbeat(state) do
    send_message(state, "0", [])
    state
  end

  defp timestamp do
    <<ret::binary-size(21), _::binary>> =
      DateTime.utc_now()
      |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")

    ret
  end

  defp process_pending_subscriptions(state) do
    if length(state.pending_subscriptions) > 0 do
      Logger.info("Processing #{length(state.pending_subscriptions)} pending subscriptions",
        source: state.process_name
      )

      instruments = state.pending_subscriptions
      no_symbols = length(instruments)
      symbols = Enum.map(instruments, &{55, &1})

      send_message(
        state,
        "V",
        [
          {262, "md_#{no_symbols}"},
          {263, "1"},
          {264, "1"},
          {265, "1"},
          {267, "2"},
          {269, "0"},
          {269, "1"},
          {146, "#{no_symbols}"}
        ] ++ symbols
      )

      %{state | pending_subscriptions: []}
    else
      state
    end
  end

  @impl true
  def handle_cast({:send_message, type, fields}, state) do
    send_message(state, type, fields)
    {:noreply, state}
  end

  def handle_cast(:request_positions, state) do
    req_id = "pos_#{System.system_time(:millisecond)}"
    today = DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601(:basic)

    send_message(state, "AN", [
      {710, req_id},
      {724, "0"},
      {263, "1"},
      {1, state.account},
      {60, timestamp()},
      {581, "1"},
      {715, today}
    ])

    {:noreply, state}
  end

  def handle_cast({:request_positions, interval}, state) do
    send(self(), :refresh_positions)
    Process.send_after(self(), :refresh_positions, interval)
    handle_cast(:request_positions, state)
  end

  def handle_cast(:request_orders, state) do
    req_id = "orders_#{System.system_time(:millisecond)}"

    send_message(state, "AF", [
      {584, req_id},
      {585, "7"}
    ])

    {:noreply, state}
  end

  @impl true
  def handle_call(:get_account, _from, state) do
    {:reply, state.account, state}
  end

  def handle_call({:get_instrument, instrument}, _from, state) do
    {:reply, state.instruments[instrument], state}
  end

  def handle_call(:list_instruments, _from, state) do
    {:reply, Map.keys(state.instruments), state}
  end

  def handle_call(:get_collateral, _from, state) do
    {:reply, state.collateral, state}
  end

  def handle_call(:request_collateral, _from, state) do
    if MapSet.member?(state.rejected_message_types, "BB") do
      {:reply, {:error, :unsupported}, state}
    else
      send_message(state, "BB", [{263, "1"}, {909, "3"}])
      {:reply, :ok, state}
    end
  end

  def handle_call(:get_positions, _from, state) do
    {:reply, state.positions, state}
  end

  def handle_call({:get_positions_by_symbol, symbol}, _from, state) do
    positions =
      state.positions
      |> Enum.filter(fn {_id, pos} -> pos.symbol == symbol end)
      |> Enum.map(fn {_id, pos} -> pos end)

    {:reply, positions, state}
  end

  def handle_call({:get_position, position_id}, _from, state) do
    {:reply, Map.get(state.positions, position_id), state}
  end

  def handle_call(:get_orders, _from, state) do
    {:reply, state.orders, state}
  end

  def handle_call({:get_order, order_id}, _from, state) do
    {:reply, Map.get(state.orders, order_id), state}
  end

  @doc """
  Subscribe to market data for one or more instruments.
  """
  @spec subscribe_market_data(
          GenServer.server(),
          binary() | [binary()],
          atom(),
          String.t()
        ) :: :ok
  def subscribe_market_data(pid, instrument, pubsub_module, pubsub_topic)
      when is_binary(instrument) do
    subscribe_market_data(pid, [instrument], pubsub_module, pubsub_topic)
  end

  def subscribe_market_data(pid, instruments, pubsub_module, pubsub_topic)
      when is_list(instruments) do
    send(pid, {:subscribe_market_data, instruments, pubsub_module, pubsub_topic})
    :ok
  end

  @doc """
  Unsubscribe from market data for one or more instruments.
  """
  @spec unsubscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  def unsubscribe_market_data(pid, instrument) when is_binary(instrument) do
    unsubscribe_market_data(pid, [instrument])
  end

  def unsubscribe_market_data(pid, instruments) when is_list(instruments) do
    send(pid, {:unsubscribe_market_data, instruments})
    :ok
  end

  @doc """
  Send a custom FIX message.
  """
  @spec send_custom_message(GenServer.server(), {binary(), list()}) :: :ok
  def send_custom_message(conn, {type, fields}) do
    GenServer.cast(conn, {:send_message, type, fields})
  end

  @doc """
  Get the account ID for this connection.
  """
  @spec get_account(GenServer.server()) :: binary()
  def get_account(conn) do
    GenServer.call(conn, :get_account)
  end

  @doc """
  Get the current collateral report data.
  """
  @spec get_collateral(GenServer.server()) :: map() | nil
  def get_collateral(conn) do
    GenServer.call(conn, :get_collateral)
  end

  @doc """
  Request a new collateral report from the server.
  """
  @spec request_collateral(GenServer.server()) :: :ok
  def request_collateral(conn) do
    GenServer.call(conn, :request_collateral)
  end

  @doc """
  Request the list of available instruments from the server.
  """
  @spec request_instruments(GenServer.server()) :: :ok
  def request_instruments(conn) do
    send_custom_message(conn, {"x", [{320, 2}, {559, "4"}]})
  end

  @doc """
  List all instruments currently known to the client.
  """
  @spec list_instruments(GenServer.server()) :: [binary()]
  def list_instruments(conn) do
    GenServer.call(conn, :list_instruments)
  end

  @doc """
  Get market data for a specific instrument.
  """
  @spec get_instrument(GenServer.server(), binary()) :: map() | nil
  def get_instrument(conn, instrument) do
    GenServer.call(conn, {:get_instrument, instrument})
  end

  @doc """
  Send a market order.

  ## Options
    * `:order_id` - Custom order ID (default: auto-generated)
    * `:account` - Account ID (default: from connection)
    * `:position_effect` - "O" (open), "C" (close) (optional)
    * `:order_type` - "1" (market), "2" (limit) (default: "1")
    * `:time_in_force` - "1" (GTC), "3" (IOC), etc. (default: "1")

  ## Examples

      FixAlchemy.Client.order(conn, "EUR/USD", 1000, :buy)
      FixAlchemy.Client.order(conn, "GBP/USD", 5000, :sell, position_effect: "C")
      FixAlchemy.Client.order(conn, "USD/JPY", 2000, :buy, order_id: "custom_123")
  """
  @spec order(GenServer.server(), binary(), integer(), atom() | binary(), keyword()) :: :ok
  def order(conn, symbol, size, side, opts \\ []) do
    order_id = opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"
    account = opts[:account] || get_account(conn)
    side = normalize_side(side)

    fields = [
      {1, account},
      {38, "#{size}"},
      {11, order_id},
      {40, opts[:order_type] || "1"},
      {54, side},
      {55, symbol},
      {59, opts[:time_in_force] || "1"},
      {60, timestamp()}
    ]

    fields =
      if opts[:position_effect] do
        fields ++ [{77, opts[:position_effect]}]
      else
        fields
      end

    fields =
      if opts[:fxcm_pos_id] do
        fields ++ [{9041, opts[:fxcm_pos_id]}]
      else
        fields
      end

    message = {"D", fields}
    send_custom_message(conn, message)
  end

  @doc """
  Close a position by ID (for hedging accounts).

  Automatically determines the close direction based on the position.

  ## Examples

      FixAlchemy.Client.close_position_by_id(conn, "74615492", 1000)
  """
  @spec close_position_by_id(GenServer.server(), binary(), integer(), keyword()) :: :ok
  def close_position_by_id(conn, position_id, size, opts \\ []) do
    position = get_position(conn, position_id)

    if is_nil(position) do
      Logger.error("Position #{position_id} not found, cannot close")
      {:error, :position_not_found}
    else
      Logger.debug("Closing position: #{inspect(position)}")

      close_side =
        case position do
          %{side: :buy} ->
            :sell

          %{side: :sell} ->
            :buy

          %{side: :long} ->
            :sell

          %{side: :short} ->
            :buy

          _ ->
            Logger.warning("Position #{position_id} has unknown side, defaulting close to sell")
            :sell
        end

      symbol = position[:symbol]

      if is_nil(symbol) do
        Logger.error("Position #{position_id} has no symbol: #{inspect(position)}")
        {:error, :no_symbol}
      else
        actual_size =
          if size do
            size
          else
            position_size = position[:size]

            if is_binary(position_size) do
              String.to_integer(position_size)
            else
              position_size
            end
          end

        if is_nil(actual_size) do
          Logger.error(
            "Could not determine position size for #{position_id}: #{inspect(position)}"
          )

          {:error, :no_size}
        else
          Logger.info("Closing position #{position_id}: #{symbol} #{close_side} #{actual_size}")

          opts =
            opts
            |> Keyword.put(:position_effect, "C")
            |> Keyword.put(:fxcm_pos_id, position_id)

          order(conn, symbol, actual_size, close_side, opts)
        end
      end
    end
  end

  @doc """
  Close all positions for a symbol.

  For hedging accounts, closes each position separately by ID.

  ## Options
    * `:side` - Filter by side (:buy or :sell). If not provided, closes all positions.

  ## Examples

      FixAlchemy.Client.close_all_for_symbol(conn, "EUR/USD")
      FixAlchemy.Client.close_all_for_symbol(conn, "USD/JPY", side: :buy)
  """
  @spec close_all_for_symbol(GenServer.server(), binary(), keyword()) :: :ok
  def close_all_for_symbol(conn, symbol, opts \\ []) do
    positions = get_positions_by_symbol(conn, symbol)

    positions =
      if side = opts[:side] do
        Enum.filter(positions, &(&1.side == side))
      else
        positions
      end

    case positions do
      [] ->
        filter_msg = if opts[:side], do: " with side #{opts[:side]}", else: ""
        Logger.warning("No positions found for #{symbol}#{filter_msg}")
        :ok

      positions ->
        Enum.each(positions, fn pos ->
          size = String.to_integer(pos.size)
          close_position_by_id(conn, pos.position_id, size, opts)
        end)

        :ok
    end
  end

  @doc """
  Close all positions for a symbol by sending orders in opposite directions.

  For hedging accounts with multiple positions, closes each position separately.

  ## Examples

      FixAlchemy.Client.close_position(conn, "EUR/USD", 1000)  # Closes 1000 of all positions
  """
  @spec close_position(GenServer.server(), binary(), integer(), keyword()) :: :ok
  def close_position(conn, symbol, size, opts \\ []) do
    positions = get_positions_by_symbol(conn, symbol)

    case positions do
      [] ->
        Logger.warning("No positions found for #{symbol}, defaulting close to sell")
        order(conn, symbol, size, :sell, Keyword.put(opts, :position_effect, "C"))

      positions ->
        Enum.each(positions, fn pos ->
          close_side =
            case pos.side do
              :buy -> :sell
              :sell -> :buy
              :long -> :sell
              :short -> :buy
            end

          order(conn, symbol, size, close_side, Keyword.put(opts, :position_effect, "C"))
        end)
    end
  end

  @doc """
  Request position report from the server.

  ## Options
    * `:interval` - If provided, requests positions every N milliseconds
  """
  @spec request_positions(GenServer.server(), keyword()) :: :ok
  def request_positions(conn, opts \\ []) do
    if interval = opts[:interval] do
      GenServer.cast(conn, {:request_positions, interval})
    else
      GenServer.cast(conn, :request_positions)
    end
  end

  @doc """
  Get a specific order by ID.

  Returns the cached order data or nil if not found.

  ## Examples

      order = FixAlchemy.Client.get_order(conn, "EUR/USD_1735480000")
  """
  @spec get_order(GenServer.server(), binary()) :: map() | nil
  def get_order(conn, order_id) do
    GenServer.call(conn, {:get_order, order_id})
  end

  @doc """
  Cancel a pending order.

  ## Examples

      FixAlchemy.Client.cancel_order(conn, "EUR/USD_1735480000")
  """
  @spec cancel_order(GenServer.server(), binary()) :: :ok
  def cancel_order(conn, order_id) do
    order = get_order(conn, order_id)

    if order do
      cancel_id = "CANCEL_#{DateTime.utc_now() |> DateTime.to_unix()}"
      symbol = order[:symbol] || order.data[:symbol]
      side = order[:side] || order.data[:side]

      fields = [
        {11, cancel_id},
        {41, order_id},
        {54, normalize_side(side)},
        {55, symbol},
        {60, timestamp()}
      ]

      send_custom_message(conn, {"F", fields})
    else
      Logger.warning("Order #{order_id} not found, cannot cancel")
      :ok
    end
  end

  @doc """
  Modify a pending order's price and/or quantity.

  ## Examples

      FixAlchemy.Client.modify_order(conn, "EUR/USD_1735480000", price: "1.0850", size: 2000)
  """
  @spec modify_order(GenServer.server(), binary(), keyword()) :: :ok
  def modify_order(conn, order_id, opts \\ []) do
    order = get_order(conn, order_id)

    if order do
      replace_id = "MODIFY_#{DateTime.utc_now() |> DateTime.to_unix()}"
      account = opts[:account] || get_account(conn)
      symbol = order[:symbol] || order.data[:symbol]
      side = order[:side] || order.data[:side]
      size = opts[:size] || order[:order_qty] || order.data[:order_qty]
      price = opts[:price]

      fields = [
        {1, account},
        {11, replace_id},
        {38, "#{size}"},
        {41, order_id},
        {54, normalize_side(side)},
        {55, symbol},
        {60, timestamp()}
      ]

      fields =
        if price do
          fields ++ [{44, "#{price}"}]
        else
          fields
        end

      send_custom_message(conn, {"G", fields})
    else
      Logger.warning("Order #{order_id} not found, cannot modify")
      :ok
    end
  end

  @doc """
  Place a limit order.

  ## Examples

      FixAlchemy.Client.limit_order(conn, "EUR/USD", 1000, :buy, "1.0850")
      FixAlchemy.Client.limit_order(conn, "GBP/USD", 5000, :sell, "1.2650", time_in_force: "3")
  """
  @spec limit_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  def limit_order(conn, symbol, size, side, price, opts \\ []) do
    opts =
      opts
      |> Keyword.put(:order_type, "2")
      |> Keyword.put(:price, price)

    fields = [
      {1, opts[:account] || get_account(conn)},
      {38, "#{size}"},
      {11, opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
      {40, "2"},
      {44, "#{price}"},
      {54, normalize_side(side)},
      {55, symbol},
      {59, opts[:time_in_force] || "1"},
      {60, timestamp()}
    ]

    fields =
      if opts[:position_effect] do
        fields ++ [{77, opts[:position_effect]}]
      else
        fields
      end

    send_custom_message(conn, {"D", fields})
  end

  @doc """
  Place a stop order.

  ## Examples

      FixAlchemy.Client.stop_order(conn, "EUR/USD", 1000, :buy, "1.0900")
      FixAlchemy.Client.stop_order(conn, "GBP/USD", 5000, :sell, "1.2600")
  """
  @spec stop_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  def stop_order(conn, symbol, size, side, stop_price, opts \\ []) do
    fields = [
      {1, opts[:account] || get_account(conn)},
      {38, "#{size}"},
      {11, opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
      {40, "3"},
      {54, normalize_side(side)},
      {55, symbol},
      {59, opts[:time_in_force] || "1"},
      {60, timestamp()},
      {99, "#{stop_price}"}
    ]

    fields =
      if opts[:position_effect] do
        fields ++ [{77, opts[:position_effect]}]
      else
        fields
      end

    send_custom_message(conn, {"D", fields})
  end

  @doc """
  Get account summary in platform standard format.

  Returns key account metrics from the collateral report.

  ## TradingBackend Standard Format

  Returns:
    - account_id: String (broker's account identifier)
    - balance: Float (account balance)
    - equity: Float (account equity/NAV)
    - margin_used: Float (used margin, 0 if not applicable)
    - margin_available: Float (available margin)
    - currency: String (account currency)
    - unrealized_pnl: Float (unrealized P&L, 0 if not available)
  """
  @spec get_account_summary(GenServer.server()) :: map() | nil
  def get_account_summary(conn) do
    require Logger
    collateral = get_collateral(conn)

    cond do
      collateral ->
        #        Logger.debug("Collateral map keys: #{inspect(Map.keys(collateral))}")
        #        Logger.debug("Full collateral data: #{inspect(collateral)}")

        balance = parse_collateral_float(Map.get(collateral, :end_cash))
        margin_used = parse_collateral_float(Map.get(collateral, :margin_used))

        %{
          account_id: Map.get(collateral, :account) || "N/A",
          balance: balance,
          equity: parse_collateral_float(Map.get(collateral, :end_cash)),
          margin_used: margin_used,
          margin_available: balance - margin_used,
          currency: "USD",
          unrealized_pnl: parse_collateral_float(Map.get(collateral, :total_net_value))
        }

      true ->
        account = get_account(conn)

        if account && account != "" do
          %{
            account_id: account,
            balance: 0.0,
            equity: 0.0,
            margin_used: 0.0,
            margin_available: 0.0,
            currency: "USD",
            unrealized_pnl: 0.0
          }
        else
          nil
        end
    end
  end

  defp parse_collateral_float(nil), do: 0.0

  defp parse_collateral_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, _} -> float
      :error -> 0.0
    end
  end

  defp parse_collateral_float(value) when is_number(value), do: value

  @doc """
  Get all cached positions.

  Returns a map of position_id => position data.
  For hedging accounts (like FXCM), multiple positions can exist for the same symbol.
  """
  @spec get_positions(GenServer.server()) :: map()
  def get_positions(conn) do
    GenServer.call(conn, :get_positions)
  end

  @doc """
  Get positions for a specific symbol.

  Returns a list of positions for the given symbol (useful for hedging accounts).
  """
  @spec get_positions_by_symbol(GenServer.server(), binary()) :: [map()]
  def get_positions_by_symbol(conn, symbol) do
    GenServer.call(conn, {:get_positions_by_symbol, symbol})
  end

  @doc """
  Get a specific position by ID.
  """
  @spec get_position(GenServer.server(), binary()) :: map() | nil
  def get_position(conn, position_id) do
    GenServer.call(conn, {:get_position, position_id})
  end

  @doc """
  Request open orders from the server.
  """
  @spec request_orders(GenServer.server()) :: :ok
  def request_orders(conn) do
    GenServer.cast(conn, :request_orders)
  end

  @doc """
  Get cached open orders.
  """
  @spec get_orders(GenServer.server()) :: map()
  def get_orders(conn) do
    GenServer.call(conn, :get_orders)
  end

  defp normalize_side(side) when side in [1, "buy", "b", "Buy", "BUY", "B", :buy], do: 1
  defp normalize_side(side) when side in [2, "sell", "s", "Sell", "SELL", "S", :sell], do: 2
  defp normalize_side(_), do: nil
end
