require "rails_helper"

# What a syncing client (or an add-on that serves one) relies on.
RSpec.describe "sync support" do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant, role: "admin") }

  def ids = response.parsed_body["data"].map { _1["id"].to_i }

  def list(**params)
    get "/api/v1/assets", params: params, headers: auth(user)
  end

  # Events published by the block, as [name, record, destroyed?].
  def events(pattern = /\A(asset_(created|updated|deleted)|collection_changed)\.dam\z/)
    seen = []
    callback = lambda do |event|
      record = event.payload[:asset] || event.payload[:collection]
      seen << [ event.name.delete_suffix(".dam"), record, record.destroyed? ]
    end
    ActiveSupport::Notifications.subscribed(callback, pattern) { yield }
    seen
  end

  describe "GET /assets?updated_since" do
    let!(:assets) { Array.new(3) { |i| create_asset(user, name: "#{i}.png") } }
    let(:time) { Time.utc(2026, 1, 1, 12) }

    before do
      assets[0].update_columns(updated_at: time + 2.hours)
      assets[1].update_columns(updated_at: time)
      assets[2].update_columns(updated_at: time + 2.hours)
    end

    it "lists changes at or after the time, oldest first and by id within the same time" do
      list(updated_since: time.iso8601)
      expect(ids).to eq([ assets[1], assets[0], assets[2] ].map(&:id))

      list(updated_since: (time + 1.second).iso8601)
      expect(ids).to eq([ assets[0], assets[2] ].map(&:id))
    end

    it "pages without repeating or skipping assets" do
      pages = (1..3).map { |page| list(updated_since: time.iso8601, per_page: 1, page: page) && ids }
      expect(pages.flatten).to eq([ assets[1], assets[0], assets[2] ].map(&:id))
    end

    it "combines with search" do
      list(updated_since: time.iso8601, q: "png")
      expect(ids).to eq([ assets[1], assets[0], assets[2] ].map(&:id))
    end

    it "orders by updated_at on request and by id otherwise" do
      list(order: "updated_at,id")
      expect(ids).to eq([ assets[1], assets[0], assets[2] ].map(&:id))

      list
      expect(ids).to eq(assets.map(&:id))
    end

    it "rejects values it doesn't understand" do
      list(updated_since: "yesterday")
      expect(response).to have_http_status(:bad_request)

      list(order: "name")
      expect(response).to have_http_status(:bad_request)
    end

    it "includes assets whose tags changed" do
      tag = Dam::Tag.create!(name: "old", tenant: tenant)
      changes = {
        "add" => -> { post "/api/v1/assets/#{assets[1].id}/add_tag", params: { tag_name: "old" }, headers: auth(user) },
        "rename" => -> { tag.reload.update!(name: "new") },
        "remove" => -> { delete "/api/v1/assets/#{assets[1].id}/remove_tag", params: { tag_id: tag.id }, headers: auth(user) }
      }

      changes.each do |name, change|
        assets[1].update_columns(updated_at: time)
        change.call
        expect(assets[1].reload.updated_at).to be > 1.minute.ago, name
      end
      expect(assets[1].tags).to be_empty
    end
  end

  it "serializes the original file's checksum and size" do
    asset = create_asset(user)
    expected = { "checksum" => Digest::MD5.base64digest(DamSpecHelpers::PNG), "byte_size" => DamSpecHelpers::PNG.bytesize }

    list
    expect(response.parsed_body["data"].first["attributes"]).to include(expected)

    get "/api/v1/assets/#{asset.id}", headers: auth(user)
    expect(response.parsed_body).to include(expected)
  end

  describe "GET /assets/:id/stream" do
    let(:png) { DamSpecHelpers::PNG.b }
    let(:asset) { create_asset(user) }

    def stream(headers = {})
      get "/api/v1/assets/#{asset.id}/stream", headers: auth(user).merge(headers)
    end

    before { stub_const("Dam::Api::V1::AssetsController::STREAM_CHUNK_SIZE", 10) }

    it "sends the whole file in chunks" do
      expect_any_instance_of(ActiveStorage::Blob).not_to receive(:download)

      stream

      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(png)
      expect(response.headers).to include("Content-Length" => png.bytesize.to_s, "Accept-Ranges" => "bytes")
      expect(response.headers["Content-Disposition"]).to start_with('attachment; filename="photo.png"')
    end

    {
      "bytes=5-27" => 5..27, "bytes=60-" => 60..-1, "bytes=-7" => -7..-1, "bytes=0-9999" => 0..-1, "bytes=3-3" => 3..3
    }.each do |header, range|
      it "serves #{header}" do
        stream("Range" => header)

        expect(response).to have_http_status(:partial_content)
        expect(response.body.b).to eq(png[range])
        first = range.begin % png.bytesize
        expect(response.headers["Content-Range"]).to eq("bytes #{first}-#{first + png[range].bytesize - 1}/#{png.bytesize}")
        expect(response.headers["Content-Length"]).to eq(png[range].bytesize.to_s)
      end
    end

    it "rejects ranges past the end" do
      stream("Range" => "bytes=9999-")
      expect(response).to have_http_status(:range_not_satisfiable)
      expect(response.headers["Content-Range"]).to eq("bytes */#{png.bytesize}")
    end

    it "resumes only the same version of the file (If-Range)" do
      stream
      etag = response.headers["ETag"]

      stream("Range" => "bytes=5-", "If-Range" => etag)
      expect(response).to have_http_status(:partial_content)

      stream("Range" => "bytes=5-", "If-Range" => '"other"')
      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(png)
    end

    it "responds with an error when the stored file is missing" do
      asset.file.blob.service.delete(asset.file.blob.key)
      stream
      expect(response).to have_http_status(:internal_server_error)
      expect(response.parsed_body["error"]).to be_present
    end
  end

  describe "events" do
    before { allow(Dam.config).to receive(:soft_delete_enabled).and_return(-> { true }) }

    it "announces an asset's life cycle" do
      asset = nil
      expect(events { asset = create_asset(user) }.first).to eq([ "asset_created", asset, false ])
      expect(events { asset.update!(name: "new.png") }).to eq([ [ "asset_updated", asset, false ] ])
      expect(events { asset.add_tag("sermon") }).to eq([ [ "asset_updated", asset, false ] ])
      expect(events { asset.soft_delete! }).to eq([ [ "asset_deleted", asset, false ] ])
      expect(events { asset.restore_from_recycle_bin! }).to eq([ [ "asset_updated", asset, false ] ])
      expect(events { asset.destroy! }.last).to eq([ "asset_deleted", asset, true ])
    end

    it "announces collection and membership changes made through the API" do
      asset = create_asset(user)
      collection = nil
      expect(events { collection = Dam::Collection.create!(name: "C", user: user, tenant: tenant, is_public: false) })
        .to eq([ [ "collection_changed", collection, false ] ])

      added = events { post "/api/v1/collections/#{collection.id}/add_asset", params: { asset_id: asset.id }, headers: auth(user) }
      expect(collection.reload.assets).to eq([ asset ])
      removed = events { delete "/api/v1/collections/#{collection.id}/remove_asset", params: { asset_id: asset.id }, headers: auth(user) }
      expect(collection.reload.assets).to be_empty
      expect([ added, removed ]).to all(eq([ [ "collection_changed", collection, false ] ]))

      collection.add_asset(asset)
      expect(events { collection.destroy! }).to eq([ [ "collection_changed", collection, true ] ])
    end

    it "announces the collections a deleted asset was in" do
      asset = create_asset(user)
      collection = Dam::Collection.create!(name: "C", user: user, tenant: tenant, is_public: false)
      collection.add_asset(asset)

      expect(events { asset.reload.destroy! }).to include([ "collection_changed", collection, false ], [ "asset_deleted", asset, true ])
    end

    it "survives a failing subscriber" do
      asset = create_asset(user)
      ActiveSupport::Notifications.subscribed(->(*) { raise "boom" }, "asset_updated.dam") do
        expect { asset.update!(name: "new.png") }.not_to raise_error
      end
      expect(asset.reload.name).to eq("new.png")
    end
  end

  describe "extension points" do
    it "adds attributes from asset_serializer_extensions to every asset representation" do
      extension = ->(asset) { { "label" => "##{asset.id}" } }
      allow(Dam.config).to receive(:asset_serializer_extensions).and_return([ extension ])
      assets = Array.new(2) { create_asset(user) }

      list
      expect(response.parsed_body["data"].map { _1.dig("attributes", "label") }).to eq(assets.map { "##{_1.id}" })
      expect(Dam::AssetSerializer.flat(assets).map { _1[:label] }).to eq(assets.map { "##{_1.id}" })
      expect(Dam::AssetSerializer.flat(assets.first)[:label]).to eq("##{assets.first.id}")
    end

    it "runs dam_assets_controller load hooks" do
      loaded = nil
      Dam::Api::V1::AssetsController # autoload
      ActiveSupport.on_load(:dam_assets_controller) { loaded = self }
      expect(loaded).to eq(Dam::Api::V1::AssetsController)
    end

    it "keeps feature flags" do
      Dam.feature_flags[:desktop_sync] = true
      expect(Dam.feature_flags).to eq(desktop_sync: true)
    ensure
      Dam.feature_flags.clear
    end
  end
end
