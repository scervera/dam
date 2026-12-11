module Dam
  # A short-lived credential that lets one user stream one asset:
  # GET /assets/:id/stream?st=<token>. <video> and <audio> elements can't send an
  # Authorization header, so they get this instead of the user's login token, which would
  # leak through logs, browser history and Referer headers and grant the whole API.
  #
  # The token is signed (HMAC-SHA256) with Dam.config.stream_token_secret and expires after
  # Dam.config.stream_token_ttl. It names the asset, its tenant and the user; the stream
  # endpoint checks all three, and asks Dam.config.stream_token_user whether the user is
  # still allowed in.
  module StreamToken
    PURPOSE = "dam_stream"

    Claims = Data.define(:asset_id, :tenant_id, :user_id)

    module_function

    def generate(asset:, user:, expires_in: Dam.config.stream_token_ttl)
      verifier.generate(
        { "asset_id" => asset.id, "tenant_id" => asset.tenant_id, "user_id" => user.id },
        purpose: PURPOSE, expires_in: expires_in
      )
    end

    # The token's Claims, or nil when it is malformed, tampered with, expired or was made
    # for another purpose.
    def verify(token)
      data = verifier.verified(token.to_s, purpose: PURPOSE)
      return unless data.is_a?(Hash) && data.values_at("asset_id", "tenant_id", "user_id").all?

      Claims.new(asset_id: data["asset_id"], tenant_id: data["tenant_id"], user_id: data["user_id"])
    rescue ArgumentError, JSON::ParserError, ActiveSupport::MessageVerifier::InvalidSignature
      nil
    end

    def verifier
      ActiveSupport::MessageVerifier.new(secret, digest: "SHA256", serializer: JSON, url_safe: true)
    end

    # Dam.config.stream_token_secret, or a key derived from the app's secret_key_base.
    def secret
      Dam.config.stream_token_secret.presence ||
        Rails.application.key_generator.generate_key("dam stream token v1", 64)
    end
  end
end
