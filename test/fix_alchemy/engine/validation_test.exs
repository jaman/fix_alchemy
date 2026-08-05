defmodule FixAlchemy.Engine.ValidationTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Engine.Validation
  alias FixAlchemy.Generator

  @spec_file Path.join([__DIR__, "..", "..", "..", "examples", "specs", "FIX44.xml"])

  setup_all do
    {:ok, spec_modules} = Generator.generate(@spec_file)
    {:ok, spec_modules: spec_modules}
  end

  setup context do
    session = %{
      fix_version: "FIX.4.4",
      sender_comp_id: "ACCEPTOR",
      target_comp_id: "INITIATOR",
      spec_modules: context.spec_modules,
      max_latency: 120
    }

    {:ok, session: session}
  end

  defp now_stamp(offset_seconds \\ 0) do
    DateTime.utc_now()
    |> DateTime.add(offset_seconds, :second)
    |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")
    |> binary_part(0, 21)
  end

  defp header(overrides \\ []) do
    base = [
      {"8", "FIX.4.4"},
      {"9", "70"},
      {"35", "0"},
      {"34", "2"},
      {"49", "INITIATOR"},
      {"56", "ACCEPTOR"},
      {"52", now_stamp()}
    ]

    Enum.reduce(overrides, base, fn {tag, value}, fields ->
      List.keystore(fields, tag, 0, {tag, value})
    end)
  end

  describe "a well-formed message" do
    test "passes", %{session: session} do
      assert :ok = Validation.validate(session, "0", header())
    end
  end

  describe "begin string" do
    test "a mismatch ends the session without a reject", %{session: session} do
      fields = header([{"8", "FIX.4.2"}])

      assert {:logout, text} = Validation.validate(session, "0", fields)
      assert text =~ "BeginString"
    end
  end

  describe "comp ids" do
    test "an unexpected SenderCompID is rejected and disconnects", %{session: session} do
      fields = header([{"49", "STRANGER"}])

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 9
      assert problem.ref_tag == 49
      assert problem.disconnect?
    end

    test "an unexpected TargetCompID is rejected and disconnects", %{session: session} do
      fields = header([{"56", "SOMEONE_ELSE"}])

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 9
      assert problem.ref_tag == 56
      assert problem.disconnect?
    end
  end

  describe "sending time" do
    test "a stamp far in the past is rejected and disconnects", %{session: session} do
      fields = header([{"52", now_stamp(-600)}])

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 10
      assert problem.disconnect?
    end

    test "a stamp far in the future is rejected", %{session: session} do
      fields = header([{"52", now_stamp(600)}])

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 10
    end

    test "a stamp within tolerance passes", %{session: session} do
      fields = header([{"52", now_stamp(-5)}])

      assert :ok = Validation.validate(session, "0", fields)
    end

    test "an unparseable stamp is a format problem", %{session: session} do
      fields = header([{"52", "not-a-timestamp"}])

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 6
      assert problem.ref_tag == 52
    end

    test "a missing stamp is a missing required tag", %{session: session} do
      fields = Enum.reject(header(), fn {tag, _value} -> tag == "52" end)

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 1
      assert problem.ref_tag == 52
    end
  end

  describe "message type" do
    test "one the dictionary does not define is rejected", %{session: session} do
      fields = header([{"35", "ZZ"}])

      assert {:reject, problem} = Validation.validate(session, "ZZ", fields)
      assert problem.reason == 11
      refute problem.disconnect?
    end
  end

  describe "tags" do
    test "one the dictionary does not define is rejected", %{session: session} do
      fields = header() ++ [{"9999", "x"}]

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 0
      assert problem.ref_tag == 9999
    end

    test "one carrying no value is rejected", %{session: session} do
      fields = header() ++ [{"112", ""}]

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 4
      assert problem.ref_tag == 112
    end

    test "one defined in the spec but not for this message type is rejected", %{session: session} do
      fields = header() ++ [{"55", "EUR/USD"}]

      assert {:reject, problem} = Validation.validate(session, "0", fields)
      assert problem.reason == 2
      assert problem.ref_tag == 55
    end

    test "one valid for this message type passes", %{session: session} do
      fields = header() ++ [{"112", "probe"}]

      assert :ok = Validation.validate(session, "0", fields)
    end

    test "the standard header and trailer are valid on every message", %{session: session} do
      fields = header([{"35", "A"}]) ++ [{"98", "0"}, {"108", "30"}, {"43", "N"}, {"10", "123"}]

      assert :ok = Validation.validate(session, "A", fields)
    end
  end

  describe "required fields" do
    test "a message missing one the spec requires is rejected", %{session: session} do
      fields = [
        {"8", "FIX.4.4"},
        {"9", "70"},
        {"35", "A"},
        {"34", "1"},
        {"49", "INITIATOR"},
        {"56", "ACCEPTOR"},
        {"52", now_stamp()},
        {"98", "0"}
      ]

      assert {:reject, problem} = Validation.validate(session, "A", fields)
      assert problem.reason == 1
      assert problem.ref_tag == 108
    end

    test "a message carrying all of them passes", %{session: session} do
      fields = [
        {"8", "FIX.4.4"},
        {"9", "70"},
        {"35", "A"},
        {"34", "1"},
        {"49", "INITIATOR"},
        {"56", "ACCEPTOR"},
        {"52", now_stamp()},
        {"98", "0"},
        {"108", "30"}
      ]

      assert :ok = Validation.validate(session, "A", fields)
    end
  end
end
