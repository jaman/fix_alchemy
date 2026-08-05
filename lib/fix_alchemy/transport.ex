defmodule FixAlchemy.Transport do
  @moduledoc """
  Socket operations over plain TCP or TLS, chosen by an atom.

  A transport is `:gen_tcp` or `:ssl`. Every function takes it as its first
  argument, so a session holds the atom in its state and never branches on it.

  Sockets are opened in `active: :once` mode. A caller that has finished
  handling a delivered packet calls `activate_once/2` to ask for the next one.
  """

  @type t :: :gen_tcp | :ssl
  @type socket :: :gen_tcp.socket() | :ssl.sslsocket()

  @doc "The transport an option set selects; `tls: true` selects `:ssl`."
  @spec from_opts(keyword()) :: t()
  def from_opts(opts) do
    if Keyword.get(opts, :tls, false), do: :ssl, else: :gen_tcp
  end

  @spec send(t(), socket(), iodata()) :: :ok | {:error, term()}
  def send(:gen_tcp, socket, data), do: :gen_tcp.send(socket, data)
  def send(:ssl, socket, data), do: :ssl.send(socket, data)

  @spec close(t(), socket()) :: :ok
  def close(:gen_tcp, socket), do: :gen_tcp.close(socket)
  def close(:ssl, socket), do: :ssl.close(socket)

  @spec controlling_process(t(), socket(), pid()) :: :ok | {:error, term()}
  def controlling_process(:gen_tcp, socket, pid), do: :gen_tcp.controlling_process(socket, pid)
  def controlling_process(:ssl, socket, pid), do: :ssl.controlling_process(socket, pid)

  @spec activate_once(t(), socket()) :: :ok | {:error, term()}
  def activate_once(:gen_tcp, socket), do: :inet.setopts(socket, active: :once)
  def activate_once(:ssl, socket), do: :ssl.setopts(socket, active: :once)

  @spec peername(t(), socket()) ::
          {:ok, {:inet.ip_address(), :inet.port_number()}} | {:error, term()}
  def peername(:gen_tcp, socket), do: :inet.peername(socket)
  def peername(:ssl, socket), do: :ssl.peername(socket)

  @doc """
  Open a listening socket on `port`.

  `port` may be 0 to let the operating system choose one; read it back with
  `listen_port/2`.
  """
  @spec listen(t(), :inet.port_number(), keyword()) :: {:ok, socket()} | {:error, term()}
  def listen(:gen_tcp, port, opts), do: :gen_tcp.listen(port, listen_opts(opts))
  def listen(:ssl, port, opts), do: :ssl.listen(port, listen_opts(opts))

  @spec listen_port(t(), socket()) :: {:ok, :inet.port_number()} | {:error, term()}
  def listen_port(:gen_tcp, socket), do: :inet.port(socket)

  def listen_port(:ssl, socket) do
    with {:ok, {_address, port}} <- :ssl.sockname(socket), do: {:ok, port}
  end

  @doc """
  Accept one connection, completing the TLS handshake when the transport is
  `:ssl`.

  The returned socket belongs to the calling process until it hands it on with
  `controlling_process/3`.
  """
  @spec accept(t(), socket(), timeout()) :: {:ok, socket()} | {:error, term()}
  def accept(:gen_tcp, listen_socket, timeout) do
    :gen_tcp.accept(listen_socket, timeout)
  end

  def accept(:ssl, listen_socket, timeout) do
    with {:ok, socket} <- :ssl.transport_accept(listen_socket, timeout),
         {:ok, connected} <- :ssl.handshake(socket, timeout) do
      {:ok, connected}
    end
  end

  defp listen_opts(extra) do
    {flags, settings} = Enum.split_with(extra, &is_atom/1)
    defaults = [active: false, reuseaddr: true, backlog: 128]

    [:binary] ++ flags ++ Keyword.merge(defaults, settings)
  end
end
