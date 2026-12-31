module Alpaca.Broker.Request (sandboxGet, httpsGet) where

import Data.ByteString (ByteString)
import Network.HTTP.Client (Request, defaultRequest, host, method, path, port, redirectCount, secure)

sandboxGet :: ByteString -> Request
sandboxGet = httpsGet "broker-api.sandbox.alpaca.markets"

httpsGet :: ByteString -> ByteString -> Request
httpsGet destination route = defaultRequest
  { method = "GET"
  , secure = True
  , host = destination
  , port = 443
  , path = route
  , redirectCount = 0
  }
