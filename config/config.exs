import Config

config :logger, :default_formatter, metadata: [:source]

import_config "#{config_env()}.exs"
