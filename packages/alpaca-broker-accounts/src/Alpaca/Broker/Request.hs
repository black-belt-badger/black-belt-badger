module Alpaca.Broker.Request (sandboxGet) where

import Data.ByteString (ByteString)
import Network.HTTP.Client (Request, defaultRequest, host, method, path, port, redirectCount, secure)

sandboxGet :: ByteString -> Request
sandboxGet route = defaultRequest
  { method = "GET"
  , secure = True
  , host = "broker-api.sandbox.alpaca.markets"
  , port = 443
  , path = route
  , redirectCount = 0
  }
