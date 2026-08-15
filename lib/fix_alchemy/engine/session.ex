defmodule FixAlchemy.Engine.Session do
  @moduledoc """
  What a FIX session is configured with, fixed for the session's lifetime.

  Built once by `new/1` and never written again: the identity the session
  presents, the dictionary it speaks, and the policy it runs under. Everything
  that changes as messages flow — sequence numbers, buffers, timers, liveness —
  belongs to `FixAlchemy.Engine`, not here.
  """

  defstruct [
    :connection_id,
    :session_name,
    :process_name,
    :sender_comp_id,
    :target_comp_id,
    :sender_sub_id,
    :target_sub_id,
    :fix_version,
    :spec_name,
    :spec_modules,
    :message_store,
    :heartbeat_interval,
    :max_latency,
    :sequence_recovery,
    :validate_checksum,
    :validate_inbound,
    :next_expected_msg_seq_num,
    :session_store_opts
  ]

  @type t :: %__MODULE__{
          connection_id: binary() | nil,
          session_name: atom() | binary(),
          process_name: binary(),
          sender_comp_id: binary(),
          target_comp_id: binary(),
          sender_sub_id: binary() | nil,
          target_sub_id: binary() | nil,
          fix_version: binary(),
          spec_name: binary() | nil,
          spec_modules: [module()],
          message_store: module(),
          heartbeat_interval: pos_integer(),
          max_latency: pos_integer(),
          sequence_recovery: boolean(),
          validate_checksum: boolean(),
          validate_inbound: boolean(),
          next_expected_msg_seq_num: boolean(),
          session_store_opts: keyword()
        }

  @doc """
  Build a session's settings from its start options.

  `:sender_comp_id`, `:target_comp_id` and `:spec_modules` are required. The
  BeginString comes from `:fix_version` when given, and otherwise from the
  dictionary itself.
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      connection_id: Keyword.get(opts, :connection_id),
      session_name: Keyword.get(opts, :session_name, :trading),
      process_name: Keyword.get(opts, :process_name, ""),
      sender_comp_id: Keyword.fetch!(opts, :sender_comp_id),
      target_comp_id: Keyword.fetch!(opts, :target_comp_id),
      sender_sub_id: Keyword.get(opts, :sender_sub_id),
      target_sub_id: Keyword.get(opts, :target_sub_id),
      fix_version: begin_string(opts),
      spec_name: Keyword.get(opts, :spec_name),
      spec_modules: Keyword.fetch!(opts, :spec_modules),
      message_store: Keyword.get(opts, :message_store, FixAlchemy.MessageStore.Memory),
      heartbeat_interval: Keyword.get(opts, :heartbeat_interval) || 30,
      max_latency: Keyword.get(opts, :max_latency) || 120,
      sequence_recovery: Keyword.get(opts, :sequence_recovery, false),
      validate_checksum: Keyword.get(opts, :validate_checksum, false),
      validate_inbound: Keyword.get(opts, :validate_inbound, false),
      next_expected_msg_seq_num: Keyword.get(opts, :next_expected_msg_seq_num, false),
      session_store_opts: Keyword.get(opts, :session_store_opts, [])
    }
  end

  defp begin_string(opts) do
    case Keyword.get(opts, :fix_version) do
      configured when is_binary(configured) and configured != "" ->
        configured

      _from_dictionary ->
        opts |> Keyword.fetch!(:spec_modules) |> dictionary_begin_string()
    end
  end

  defp dictionary_begin_string(spec_modules) do
    case Enum.find(spec_modules, &function_exported?(&1, :begin_string, 0)) do
      nil -> raise "no dictionary in #{inspect(spec_modules)} declares a BeginString"
      meta_module -> meta_module.begin_string()
    end
  end
end
