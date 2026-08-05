defmodule FixAlchemy.SessionConfig do
  @moduledoc """
  One FIX session of a connection: its name, its SenderCompID, the roles it
  serves, and the shared settings it overrides.

  A connection's config is shared settings plus a list of sessions. A session's
  **name** identifies it within its connection and is the second element of
  every registry key it owns; its **SenderCompID** is its own, because two
  sessions to the same venue are told apart by exactly that and no venue accepts
  two carrying the same one; its **roles** say what it is for, and are what
  callers resolve against. Everything else it inherits from the shared settings
  until it names an override.

  Sessions are declared under the `:sessions` key of a connection config, as
  maps or keyword lists:

      [
        host: "fix.example.com",
        port: 5001,
        target_comp_id: "VENUE",
        sessions: [
          %{name: "order", roles: [:trading], sender_comp_id: "ACME_ORD"},
          %{
            name: "quote",
            roles: [:market_data],
            sender_comp_id: "ACME_MD",
            overrides: %{port: 5002}
          }
        ]
      ]

  Overrides may also be written flat alongside `name`, `roles` and
  `sender_comp_id`. Keys and role names may be atoms or strings, so a config
  read back from storage needs no conversion before it is used.

  A config carrying no `:sessions` declares its sessions through the flat
  `host`/`port`/`sender_comp_id` and `host_md`/`port_md`/`sender_comp_id_md`
  groups instead; `from_connection_config/1` reads those as the two sessions
  `:trading` and `:md`.

  ## Rules

    * A session is configured only when it carries its own sender comp id and
      its resolved host and port are both present; one that is not is dropped.
    * Any connection setting may be overridden. An override naming a setting
      nothing recognises is dropped; one holding the same value as the shared
      setting is kept, since a session that states a value owns it.
    * Names are unique within a connection. A blank name becomes `"session<n>"`
      for its position, and a repeated name gains a `-<n>` suffix.
    * Roles outside `known_roles/0` are dropped. A session declaring none serves
      `:trading`.
    * When no session declares `:market_data`, the first session declaring
      `:trading` serves it too, so market data rides the trading session.
  """

  @enforce_keys [:name, :roles, :sender_comp_id, :overrides]
  defstruct [:name, :roles, :sender_comp_id, :overrides]

  @type name :: atom() | binary()
  @type role :: :trading | :market_data | :drop_copy | :ops | :back_office
  @type t :: %__MODULE__{
          name: name(),
          roles: [role()],
          sender_comp_id: binary(),
          overrides: keyword()
        }

  @known_roles [:trading, :market_data, :drop_copy, :ops, :back_office]

  @reserved_keys [:name, :roles, :sender_comp_id, :overrides]

  @value_types %{
    port: :integer,
    heartbeat_interval: :integer,
    connect_timeout: :integer,
    tls: :boolean,
    sequence_recovery: :boolean,
    validate_checksum: :boolean,
    two_step_login: :boolean,
    user_on_login: :boolean,
    defer_ready: :boolean
  }

  @doc "The roles a session may declare."
  @spec known_roles() :: [role()]
  def known_roles, do: @known_roles

  @doc """
  The sessions a connection config declares, in declaration order.

  Accepts the config as a keyword list or as a map with atom or string keys.
  Sessions that are not fully configured are dropped, so an empty list means
  the config names no usable session.
  """
  @spec from_connection_config(keyword() | map()) :: [t()]
  def from_connection_config(config) do
    shared = Map.new([:host, :port], fn key -> {key, get(config, key)} end)

    config
    |> declared_sessions()
    |> Enum.with_index(1)
    |> Enum.map(fn {session, index} -> named(session, index) end)
    |> unique_names()
    |> Enum.filter(&configured?(&1, shared))
    |> with_market_data_role()
  end

  @doc "Whether `session` serves `role`."
  @spec serves?(t(), role()) :: boolean()
  def serves?(%__MODULE__{roles: roles}, role), do: role in roles

  @doc """
  The session serving `role`, falling back to one serving `:trading`.

  Returns `:error` when neither exists.
  """
  @spec resolve([t()], role()) :: {:ok, t()} | :error
  def resolve(sessions, role) do
    case Enum.find(sessions, &serves?(&1, role)) do
      nil -> sessions |> Enum.find(&serves?(&1, :trading)) |> wrap()
      session -> {:ok, session}
    end
  end

  @doc "`base_opts` with the session's overrides, comp id, name and roles applied."
  @spec session_opts(t(), keyword()) :: keyword()
  def session_opts(%__MODULE__{} = session, base_opts) do
    base_opts
    |> Keyword.merge(session.overrides)
    |> Keyword.put(:sender_comp_id, session.sender_comp_id)
    |> Keyword.put(:session_name, session.name)
    |> Keyword.put(:session_roles, session.roles)
  end

  @doc """
  Coerce `value` to the type connection setting `key` is carried as.

  Strings are trimmed; a setting the engine holds as an integer or a boolean is
  parsed from its string form.
  """
  @spec cast(atom(), term()) :: term()
  def cast(key, value) when is_binary(value) do
    case Map.get(@value_types, key) do
      :integer -> parse_integer(value)
      :boolean -> String.trim(value) in ["true", "on", "1"]
      _string -> String.trim(value)
    end
  end

  def cast(_key, value), do: value

  @doc """
  The session as connection-form parameters, with string keys.

  Overrides are nested under `"overrides"`, so a form renders exactly the
  settings the session states and leaves the rest inherited.
  """
  @spec to_params(t()) :: %{binary() => term()}
  def to_params(%__MODULE__{} = session) do
    %{
      "name" => to_string(session.name),
      "roles" => Enum.map(session.roles, &Atom.to_string/1),
      "sender_comp_id" => session.sender_comp_id,
      "overrides" =>
        Map.new(session.overrides, fn {key, value} ->
          {Atom.to_string(key), to_string(value)}
        end)
    }
  end

  defp wrap(nil), do: :error
  defp wrap(session), do: {:ok, session}

  defp declared_sessions(config) do
    case get(config, :sessions) do
      list when is_list(list) and list != [] -> Enum.map(list, &build/1)
      _absent -> legacy_sessions(config)
    end
  end

  defp build(entry) do
    fields = entry_fields(entry)

    %__MODULE__{
      name: fields |> Map.get(:name) |> normalize_name(),
      roles: fields |> Map.get(:roles) |> normalize_roles(),
      sender_comp_id: fields |> Map.get(:sender_comp_id) |> normalize_comp_id(),
      overrides: overrides(fields)
    }
  end

  defp entry_fields(entry) when is_list(entry), do: entry |> Map.new() |> entry_fields()

  defp entry_fields(entry) when is_map(entry) do
    for {key, value} <- entry, resolved = setting_key(key), into: %{}, do: {resolved, value}
  end

  defp setting_key(key) when is_atom(key), do: key

  defp setting_key(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> nil
  end

  defp overrides(fields) do
    nested =
      case Map.get(fields, :overrides) do
        nested when is_map(nested) or is_list(nested) -> entry_fields(nested)
        _absent -> %{}
      end

    fields
    |> Map.drop(@reserved_keys)
    |> Map.merge(nested)
    |> Enum.map(fn {key, value} -> {key, cast(key, value)} end)
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Enum.sort()
  end

  defp parse_integer(value) do
    case value |> String.trim() |> Integer.parse() do
      {integer, ""} -> integer
      _other -> nil
    end
  end

  defp normalize_comp_id(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_comp_id(_absent), do: nil

  defp normalize_name(name) when is_atom(name) and not is_nil(name), do: name

  defp normalize_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_name(_other), do: nil

  defp normalize_roles(roles) when is_list(roles) do
    case roles |> Enum.flat_map(&normalize_role/1) |> Enum.uniq() do
      [] -> [:trading]
      declared -> declared
    end
  end

  defp normalize_roles(role) when is_atom(role) or is_binary(role), do: normalize_roles([role])

  defp normalize_roles(_absent), do: [:trading]

  defp normalize_role(role) when role in @known_roles, do: [role]

  defp normalize_role(role) when is_binary(role) do
    Enum.filter(@known_roles, &(Atom.to_string(&1) == String.trim(role)))
  end

  defp normalize_role(_unknown), do: []

  defp named(%__MODULE__{name: nil} = session, index), do: %{session | name: "session#{index}"}
  defp named(session, _index), do: session

  defp unique_names(sessions) do
    sessions
    |> Enum.reduce({[], MapSet.new()}, fn session, {kept, taken} ->
      name = available_name(session.name, session.name, taken, 2)
      {[%{session | name: name} | kept], MapSet.put(taken, to_string(name))}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp available_name(candidate, base, taken, attempt) do
    if MapSet.member?(taken, to_string(candidate)) do
      available_name("#{base}-#{attempt}", base, taken, attempt + 1)
    else
      candidate
    end
  end

  defp configured?(%__MODULE__{sender_comp_id: nil}, _shared), do: false

  defp configured?(%__MODULE__{overrides: overrides}, shared) do
    Enum.all?([:host, :port], fn key ->
      present?(Keyword.get(overrides, key, Map.get(shared, key)))
    end)
  end

  defp with_market_data_role(sessions) do
    if Enum.any?(sessions, &serves?(&1, :market_data)) do
      sessions
    else
      case Enum.find_index(sessions, &serves?(&1, :trading)) do
        nil -> sessions
        index -> List.update_at(sessions, index, &%{&1 | roles: &1.roles ++ [:market_data]})
      end
    end
  end

  defp legacy_sessions(config) do
    trading =
      legacy_session(config, :trading, [:trading], :host, :port, :sender_comp_id, false)

    market_data =
      legacy_session(config, :md, [:market_data], :host_md, :port_md, :sender_comp_id_md, true)

    trading ++ market_data
  end

  defp legacy_session(config, name, roles, host_key, port_key, comp_id_key, override_transport?) do
    host = cast(:host, get(config, host_key))
    port = cast(:port, get(config, port_key))
    comp_id = normalize_comp_id(get(config, comp_id_key))

    if present?(host) and present?(port) and present?(comp_id) do
      [
        %__MODULE__{
          name: name,
          roles: roles,
          sender_comp_id: comp_id,
          overrides: if(override_transport?, do: Enum.sort(host: host, port: port), else: [])
        }
      ]
    else
      []
    end
  end

  defp get(config, key) when is_list(config), do: Keyword.get(config, key)

  defp get(config, key) when is_map(config) do
    case Map.fetch(config, key) do
      {:ok, value} -> value
      :error -> Map.get(config, Atom.to_string(key))
    end
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?([]), do: false
  defp present?(_value), do: true
end
