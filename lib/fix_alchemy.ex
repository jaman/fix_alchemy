defmodule FixAlchemy do
  @moduledoc """
  FIX protocol engine for Elixir.

  Frames the FIX byte stream, runs the session protocol, and routes each
  inbound message to your code by type through a keyed pub/sub bus. A message
  you subscribe to is delivered raw and decoded at the point of use; a message
  no one subscribes to is dropped after the cheap type scan.

  ## Quick start

      {:ok, conn} = FixAlchemy.connect(
        host: "fix.example.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_comp_id: "SERVER"
      )

      FixAlchemy.subscribe(conn, "W", "EUR/USD")
      FixAlchemy.send_message(conn, {"V", [{55, "EUR/USD"}, {263, "1"}]})

  ## Architecture

  - `FixAlchemy.Parser` - framing and per-message field decode
  - `FixAlchemy.Client` - the session process: socket, protocol, dispatch bus
  - `FixAlchemy.Dispatch` - the keyed subscription state
  """

  alias FixAlchemy.Client

  @doc """
  Establish a FIX connection to a server.

  Returns `{:ok, pid}` on success or `{:error, reason}` on failure.

  ## Options

    * `:host` - Server hostname (required)
    * `:port` - Server port (required)
    * `:username` - FIX username (required)
    * `:sender_comp_id` - Sender component ID (required)
    * `:target_comp_id` - Target component ID (required)
    * `:password` - FIX password (optional)
    * `:sender_sub_id` - SenderSubID (50), sent when set
    * `:target_sub_id` - TargetSubID (57), sent when set
    * `:fix_version` - FIX version string (default: "FIX.4.4")
    * `:heartbeat_interval` - Heartbeat interval in seconds (default: 30)
    * `:reset_seq_number` - Reset sequence on login (default: "Y")
    * `:user_on_login` - Send username/password in logon message (default: false)
    * `:handlers` - Subscriber modules to supervise with the session (default: [])
    * `:connection_id` - Unique ID for Registry naming (default: auto-generated)
    * `:spec_file` - Path to FIX spec XML file (default: from app config)
    * `:app_spec_file` - Path to the application dictionary XML, required when
      `:spec_file` is a FIXT transport dictionary (default: from app config)
  """
  @spec connect(keyword()) :: GenServer.on_start()
  def connect(opts) do
    opts =
      if Keyword.has_key?(opts, :connection_id) do
        opts
      else
        Keyword.put(opts, :connection_id, generate_connection_id())
      end

    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)

    with {:ok, _supervisor} <-
           DynamicSupervisor.start_child(
             FixAlchemy.ClientSupervisor,
             {FixAlchemy.SessionSupervisor, opts}
           ) do
      case Registry.lookup(FixAlchemy.Registry, {connection_id, session_name}) do
        [{pid, _}] -> {:ok, pid}
        [] -> {:error, :client_not_started}
      end
    end
  end

  defp generate_connection_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  @spec disconnect(GenServer.server()) :: :ok
  defdelegate disconnect(conn), to: Client, as: :stop

  @doc """
  Subscribe the calling process to a message type on this session.

    * `subscribe(conn, type)` — every message of that type
    * `subscribe(conn, type, value)` — where the routing tag equals `value`
    * `subscribe(conn, type, :all, tag: t, where: fun)` — where `fun.(value)`

  ## Examples

      FixAlchemy.subscribe(conn, "W", "EUR/USD")
      FixAlchemy.subscribe(conn, "8", :all, tag: 271, where: &(String.to_integer(&1) > 10_000))
  """
  @spec subscribe(GenServer.server(), binary(), binary() | :all, keyword()) :: :ok
  def subscribe(conn, type, value \\ :all, opts \\ []) do
    Client.subscribe(conn, self(), type, value, opts)
  end

  @doc "Remove every subscription held by the calling process (or `subscriber`)."
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(conn, subscriber \\ nil) do
    Client.unsubscribe(conn, subscriber || self())
  end

  @doc """
  Send a custom FIX message built from `{msg_type, fields}`.

  ## Examples

      FixAlchemy.send_message(conn, {"D", [{55, "EUR/USD"}, {54, "1"}, {38, "1000"}]})
  """
  @spec send_message(GenServer.server(), {binary(), list()}) :: :ok
  defdelegate send_message(conn, message), to: Client, as: :send_custom_message

  @doc "Trading capabilities derived from the connection's FIX specification."
  @spec get_capabilities(GenServer.server()) :: FixAlchemy.Capabilities.t()
  defdelegate get_capabilities(conn), to: Client
end
