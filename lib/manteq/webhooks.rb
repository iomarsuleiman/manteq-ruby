require "base64"
require "openssl"

module Manteq
  module Webhooks
    def self.verify(raw_body:, webhook_id:, timestamp:, signature_header:, secret:, now: Time.now.to_i, tolerance_seconds: 300)
      return false unless tolerance_seconds.is_a?(Integer) && tolerance_seconds > 0
      return false if raw_body.nil? || [webhook_id, timestamp, signature_header, secret].any? { |v| v.nil? || v.to_s.empty? }
      ts_str = timestamp.to_s
      return false unless ts_str.match?(/\A[0-9]{1,12}\z/)
      ts = Integer(ts_str, 10)
      return false if (now - ts) > tolerance_seconds || (ts - now) > tolerance_seconds
      key = Base64.strict_decode64(secret.sub(/\Awhsec_/, ""))
      return false if key.empty?
      expected = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "#{webhook_id}.#{ts_str}.#{raw_body}"))
      signature_header.split.first(20).any? do |part|
        pieces = part.split(",")
        pieces.length == 2 && pieces[0] == "v1" && !pieces[1].empty? && pieces[1].bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(expected, pieces[1])
      end
    rescue ArgumentError
      false
    end
  end
end
