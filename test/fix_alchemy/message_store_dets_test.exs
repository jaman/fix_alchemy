defmodule FixAlchemy.MessageStoreDetsTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.MessageStore.Dets

  setup do
    dir = Path.join(System.tmp_dir!(), "fix_dets_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp store(dir, key), do: Dets.new(dir: dir, session_key: key)

  describe "storing and replaying" do
    test "returns messages in the requested range, ascending", %{dir: dir} do
      store = store(dir, {"FIX.4.4", "A", "B"})

      store = Enum.reduce(3..1//-1, store, &Dets.put(&2, &1, "msg#{&1}"))

      assert Dets.fetch_range(store, 1, 3) == [{1, "msg1"}, {2, "msg2"}, {3, "msg3"}]
      assert Dets.fetch_range(store, 2, 2) == [{2, "msg2"}]
      assert Dets.fetch_range(store, 5, 9) == []
    end

    test "reset discards everything", %{dir: dir} do
      store = dir |> store({"FIX.4.4", "A", "B"}) |> Dets.put(1, "msg1")

      store = Dets.reset(store)

      assert Dets.fetch_range(store, 1, 10) == []
    end

    test "keeps sessions with different identities in separate files", %{dir: dir} do
      one = dir |> store({"FIX.4.4", "A", "B"}) |> Dets.put(1, "for-b")
      two = store(dir, {"FIX.4.4", "A", "C"})

      assert Dets.fetch_range(two, 1, 10) == []
      assert Dets.fetch_range(one, 1, 10) == [{1, "for-b"}]
      assert length(File.ls!(dir)) == 2
    end
  end

  describe "outliving the process" do
    test "messages survive the store being closed and reopened", %{dir: dir} do
      key = {"FIX.4.4", "ACME", "VENUE"}

      store = dir |> store(key) |> Dets.put(7, "durable")
      :ok = Dets.close(store)

      reopened = store(dir, key)

      assert Dets.fetch_range(reopened, 1, 10) == [{7, "durable"}]
    end

    test "messages survive the process that wrote them", %{dir: dir} do
      key = {"FIX.4.4", "ACME", "VENUE"}
      parent = self()

      writer =
        spawn(fn ->
          dir |> store(key) |> Dets.put(4, "written elsewhere")
          send(parent, :written)
          receive do: (:stop -> :ok)
        end)

      assert_receive :written, 1000
      reference = Process.monitor(writer)
      send(writer, :stop)
      assert_receive {:DOWN, ^reference, :process, _pid, _reason}, 1000

      assert Dets.fetch_range(store(dir, key), 1, 10) == [{4, "written elsewhere"}]
    end
  end

  describe "configuration" do
    test "a missing directory is refused with a usable message" do
      assert_raise ArgumentError, ~r/requires a directory/, fn ->
        Dets.new(session_key: {"FIX.4.4", "A", "B"})
      end
    end

    test "the directory is created when absent", %{dir: dir} do
      nested = Path.join(dir, "deep/deeper")
      refute File.exists?(nested)

      _store = Dets.new(dir: nested, session_key: {"FIX.4.4", "A", "B"})

      assert File.dir?(nested)
    end
  end

  describe "as a session's store" do
    test "the engine keys the file by the session it belongs to", %{dir: dir} do
      {:ok, spec_modules} =
        FixAlchemy.Generator.generate(
          Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
        )

      _engine =
        FixAlchemy.Engine.new(
          sender_comp_id: "ACME",
          target_comp_id: "VENUE",
          fix_version: "FIX.4.4",
          spec_modules: spec_modules,
          sequence_recovery: true,
          message_store: Dets,
          message_store_opts: [dir: dir]
        )

      assert File.ls!(dir) == ["FIX.4.4-ACME-VENUE.dets"]
    end
  end
end
