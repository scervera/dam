require "rails_helper"

# GET /assets/:id/stream must not need the login token in the URL: browsers get a
# short-lived, single-asset URL from GET /assets/:id/stream_url instead.
RSpec.describe "Stream credentials" do
  include ActiveSupport::Testing::TimeHelpers

  let(:png) { DamSpecHelpers::PNG.b }
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }
  let(:asset) { create_asset(user) }

  def stream_url_for(asset, as: user)
    get "/api/v1/assets/#{asset.id}/stream_url", headers: auth(as)
    response.parsed_body
  end

  # The path and query of a URL from stream_url, to request it in the test app.
  def path_of(url) = URI(url).request_uri

  def token_for(asset, as: user, expires_in: 2.hours) = Dam::StreamToken.generate(asset: asset, user: as, expires_in: expires_in)

  describe "login token in ?token=" do
    it "is rejected" do
      get "/api/v1/assets/#{asset.id}/stream", params: { token: user.api_token }
      expect(response).to have_http_status(:unauthorized)
    end

    it "is accepted, with a deprecation warning, when accept_session_token_in_query is on" do
      allow(Dam.config).to receive(:accept_session_token_in_query).and_return(true)
      allow(Rails.logger).to receive(:warn).and_call_original

      get "/api/v1/assets/#{asset.id}/stream", params: { token: user.api_token }

      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(png)
      expect(Rails.logger).to have_received(:warn).with(/DEPRECATION.*accept_session_token_in_query/)
    end
  end

  describe "GET /assets/:id/stream_url" do
    it "returns a signed stream URL that plays the file, with ranges, while files are on Disk", :disk_storage do
      body = stream_url_for(asset)

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(body["url"]).to match(%r{/api/v1/assets/#{asset.id}/stream\?st=[^&]+\z})
      expect(body["url"]).not_to include(user.api_token)
      expect(Time.iso8601(body["expires_at"])).to be_within(1.minute).of(2.hours.from_now)

      get path_of(body["url"])
      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(png)

      get path_of(body["url"]), headers: { "Range" => "bytes=5-27" }
      expect(response).to have_http_status(:partial_content)
      expect(response.body.b).to eq(png[5..27])
    end

    # With S3 storage the URL is signed by the bucket, which serves the file and ranges itself.
    it "returns a URL signed by the bucket that serves the file, with ranges, with S3 storage", :s3_storage do
      body = stream_url_for(asset)

      expect(response).to have_http_status(:ok)
      expect(body["url"]).to start_with(ENV.fetch("S3_ENDPOINT")).and include("X-Amz-Signature")
      expect(body["url"]).not_to include(user.api_token)

      url = URI(body["url"])
      expect(Net::HTTP.get_response(url).body.b).to eq(png)
      ranged = Net::HTTP.start(url.host, url.port, use_ssl: url.scheme == "https") { |http| http.get(url.request_uri, "Range" => "bytes=5-27") }
      expect(ranged.code).to eq("206")
      expect(ranged.body.b).to eq(png[5..27])
    end

    it "streams through the app from the bucket when stream_url_strategy is :signed", :s3_storage do
      allow(Dam.config).to receive(:stream_url_strategy).and_return(:signed)
      get path_of(stream_url_for(asset)["url"]), headers: { "Range" => "bytes=5-27" }
      expect(response).to have_http_status(:partial_content)
      expect(response.body.b).to eq(png[5..27])
    end

    it "honors stream_token_ttl" do
      allow(Dam.config).to receive_messages(stream_token_ttl: 10.minutes, stream_url_strategy: :signed)
      expect(Time.iso8601(stream_url_for(asset)["expires_at"])).to be_within(1.minute).of(10.minutes.from_now)
    end

    it "returns a presigned storage URL when the service can presign" do
      allow(Dam::AssetUrls).to receive(:presignable?).and_return(true)
      allow_any_instance_of(ActiveStorage::Blob).to receive(:url) do |_blob, **options|
        expect(options).to include(expires_in: 15.minutes, disposition: :attachment)
        expect(options[:filename].to_s).to eq("photo.png")
        "https://bucket.example.com/key?X-Amz-Signature=abc"
      end

      body = stream_url_for(asset)

      expect(body["url"]).to eq("https://bucket.example.com/key?X-Amz-Signature=abc")
      expect(Time.iso8601(body["expires_at"])).to be_within(1.minute).of(15.minutes.from_now)
    end

    it "serves video and audio inline from storage" do
      asset.file.blob.update!(content_type: "video/mp4")
      allow(Dam::AssetUrls).to receive(:presignable?).and_return(true)
      allow_any_instance_of(ActiveStorage::Blob).to receive(:url) do |_blob, **options|
        expect(options[:disposition]).to eq(:inline)
        "https://bucket.example.com/key"
      end

      expect(stream_url_for(asset)["url"]).to eq("https://bucket.example.com/key")
    end

    it "falls back to a signed stream URL when presigning fails" do
      allow(Dam::AssetUrls).to receive(:presignable?).and_return(true)
      allow_any_instance_of(ActiveStorage::Blob).to receive(:url).and_raise(ArgumentError, "no credentials")

      expect(stream_url_for(asset)["url"]).to include("/stream?st=")
    end

    it "uses the signed stream URL for storage that can presign when stream_url_strategy is :signed" do
      allow(Dam.config).to receive(:stream_url_strategy).and_return(:signed)
      allow(Dam::AssetUrls).to receive(:presignable?).and_return(true)

      expect(stream_url_for(asset)["url"]).to include("/stream?st=")
    end

    it "requires the Authorization header" do
      get "/api/v1/assets/#{asset.id}/stream_url", params: { token: user.api_token }
      expect(response).to have_http_status(:unauthorized)
    end

    it "is 404 for another tenant's asset" do
      foreign = create_asset(create_user(create_tenant("Other")))
      stream_url_for(foreign)
      expect(response).to have_http_status(:not_found)
    end

    it "is 403 or 404 when the user may not download the asset" do
      allow_any_instance_of(Dam::AssetPolicy).to receive(:download?).and_return(false)
      stream_url_for(asset)
      expect(response.status).to be_in([ 403, 404 ])
    end
  end

  describe "stream tokens (?st=)" do
    it "can't stream another asset of the same tenant" do
      other = create_asset(user, name: "other.png")
      get "/api/v1/assets/#{other.id}/stream", params: { st: token_for(asset) }
      expect(response).to have_http_status(:unauthorized)
    end

    it "can't stream another tenant's asset" do
      foreign = create_asset(create_user(create_tenant("Other")))
      get "/api/v1/assets/#{foreign.id}/stream", params: { st: token_for(asset) }
      expect(response).to have_http_status(:unauthorized)
    end

    it "can't stream an asset outside the tenant it names" do
      other_tenant = create_tenant("Other")
      outsider = create_user(other_tenant)
      # A token claiming the asset belongs to another tenant (e.g. issued before a move).
      forged = Dam::StreamToken.verifier.generate(
        { "asset_id" => asset.id, "tenant_id" => other_tenant.id, "user_id" => outsider.id },
        purpose: Dam::StreamToken::PURPOSE, expires_in: 1.hour
      )

      get "/api/v1/assets/#{asset.id}/stream", params: { st: forged }

      expect(response).to have_http_status(:not_found)
    end

    it "expires" do
      token = token_for(asset, expires_in: 1.minute)
      travel 2.minutes do
        get "/api/v1/assets/#{asset.id}/stream", params: { st: token }
      end
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects tampered tokens, tokens for another purpose and other secrets" do
      token = token_for(asset)
      other_purpose = Dam::StreamToken.verifier.generate(
        { "asset_id" => asset.id, "tenant_id" => tenant.id, "user_id" => user.id }, purpose: "other"
      )
      allow(Dam.config).to receive(:stream_token_secret).and_return("a" * 64)
      other_secret = token_for(asset)
      allow(Dam.config).to receive(:stream_token_secret).and_call_original

      [ "#{token}x", token.reverse, other_purpose, other_secret, "garbage", user.api_token ].each do |st|
        get "/api/v1/assets/#{asset.id}/stream", params: { st: st }
        expect(response).to have_http_status(:unauthorized), "accepted #{st.inspect}"
      end
    end

    it "is rejected once the user is disabled, deleted or leaves the tenant" do
      token = token_for(asset)

      user.update!(disabled_at: Time.current)
      get "/api/v1/assets/#{asset.id}/stream", params: { st: token }
      expect(response).to have_http_status(:unauthorized)

      user.update!(disabled_at: nil, tenant: create_tenant("Elsewhere"))
      get "/api/v1/assets/#{asset.id}/stream", params: { st: token }
      expect(response).to have_http_status(:unauthorized)
    end

    it "asks the host's stream_token_user hook" do
      token = token_for(asset)
      calls = []
      allow(Dam.config).to receive(:stream_token_user).and_return(->(user_id, t) { calls << [ user_id, t ]; nil })

      get "/api/v1/assets/#{asset.id}/stream", params: { st: token }

      expect(response).to have_http_status(:unauthorized)
      expect(calls).to eq([ [ user.id, tenant ] ])
    end

    it "still checks the user may download the asset" do
      allow_any_instance_of(Dam::AssetPolicy).to receive(:download?).and_return(false)
      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }
      expect(response.status).to be_in([ 403, 404 ])
    end

    it "lets a token from one user's stream_url work in a fresh session (no cookies or headers)" do
      allow(Dam.config).to receive(:stream_url_strategy).and_return(:signed)
      url = stream_url_for(asset)["url"]
      reset!
      get path_of(url)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "response headers on /stream" do
    it "sends no-referrer and private, no-store" do
      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }

      expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
      expect(response.headers["Cache-Control"]).not_to include("public")
    end

    it "keeps the stream token out of the app's logs" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      expect(filter.filter("st" => "secret", "status" => "ok")).to eq("st" => "[FILTERED]", "status" => "ok")
    end

    it "sends no CORS headers by default" do
      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }, headers: { "Origin" => "https://evil.example" }
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
    end

    it "echoes allowed origins only" do
      allow(Dam.config).to receive(:stream_allowed_origins).and_return([ "https://app.example.com" ])

      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }, headers: { "Origin" => "https://app.example.com" }
      expect(response.headers["Access-Control-Allow-Origin"]).to eq("https://app.example.com")
      expect(response.headers["Vary"]).to include("Origin")

      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }, headers: { "Origin" => "https://evil.example" }
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
    end

    it "accepts a callable for stream_allowed_origins" do
      allow(Dam.config).to receive(:stream_allowed_origins).and_return(->(origin) { origin.end_with?(".example.com") })

      get "/api/v1/assets/#{asset.id}/stream", params: { st: token_for(asset) }, headers: { "Origin" => "https://a.example.com" }
      expect(response.headers["Access-Control-Allow-Origin"]).to eq("https://a.example.com")
    end
  end

  describe "memory use" do
    before { stub_const("Dam::Api::V1::AssetsController::STREAM_CHUNK_SIZE", 10) }

    it "reads only the requested range from storage, a chunk at a time" do
      token = token_for(asset)
      reads = []
      allow_any_instance_of(ActiveStorage::Blob).to receive(:download_chunk).and_wrap_original do |original, range|
        reads << range
        original.call(range)
      end
      expect_any_instance_of(ActiveStorage::Blob).not_to receive(:download)
      expect_any_instance_of(ActiveStorage::Blob.service.class).not_to receive(:download)

      get "/api/v1/assets/#{asset.id}/stream", params: { st: token }, headers: { "Range" => "bytes=5-27" }

      expect(response.body.b).to eq(png[5..27])
      expect(reads).to eq([ 5..14, 15..24, 25..27 ])
    end
  end
end
