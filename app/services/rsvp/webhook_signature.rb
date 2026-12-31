module Rsvp
  # Signs and checks RSVP webhooks, both directions: hex HMAC-SHA256 of
  # "<timestamp>.<raw body>" with the event's secret.
  module WebhookSignature
    HEADER = 'X-EventzFlow-Signature'.freeze
    TIMESTAMP_HEADER = 'X-EventzFlow-Timestamp'.freeze
    TOLERANCE = 5.minutes

    def self.sign(secret, timestamp, body)
      OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{body}")
    end

    def self.valid?(secret:, timestamp:, body:, signature:)
      sent_at = Integer(timestamp.to_s, 10, exception: false)
      return false if sent_at.nil? || (Time.current.to_i - sent_at).abs > TOLERANCE

      ActiveSupport::SecurityUtils.secure_compare(sign(secret, sent_at, body), signature.to_s)
    end
  end
end
