require "rails_helper"

RSpec.describe "Files the library already has" do
  let(:tenant) { create_tenant }
  let(:owner) { create_user(tenant, role: "owner") }
  let(:writer) { create_user(tenant) }
  let(:headers) { auth(writer) }
  let(:png) { DamSpecHelpers::PNG }
  let(:md5) { Digest::MD5.base64digest(png) }

  around do |example|
    Dir.mktmpdir do |dir|
      root = Dam.config.upload_root
      Dam.config.upload_root = dir
      example.run
    ensure
      Dam.config.upload_root = root
    end
  end

  def json = response.parsed_body

  def announce(**attrs)
    post "/api/v1/uploads", params: { upload: { filename: "copy.png", byte_size: png.bytesize, content_type: "image/png" }.merge(attrs) },
                            headers: headers, as: :json
    json["id"]
  end

  def send_checksum(id, checksum = md5) = post("/api/v1/uploads/#{id}/checksum", params: { checksum: checksum }, headers: headers, as: :json)

  def send_file(id)
    put "/api/v1/uploads/#{id}/piece?offset=0", params: png, headers: headers.merge("CONTENT_TYPE" => "application/octet-stream")
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { post "/api/v1/uploads/#{id}/finish", headers: headers }
    get "/api/v1/uploads/#{id}", headers: headers
  end

  def png_upload(name = "copy.png") = Rack::Test::UploadedFile.new(StringIO.new(png), "image/png", original_filename: name)

  describe "uploads in pieces" do
    it "wants a checksum only when it has a file of that size" do
      announce
      expect(json["checksum_wanted"]).to be(false)
      create_asset(owner)
      announce
      expect(json["checksum_wanted"]).to be(true)
      announce(byte_size: png.bytesize + 1)
      expect(json["checksum_wanted"]).to be(false)
    end

    it "finishes from the checksum alone, adding the tags, collection and drop zone to the asset" do
      existing = create_asset(owner)
      existing.add_tag("Beach")
      collection = Dam::Collection.create!(tenant: tenant, user: writer, name: "Mine", is_public: false)
      zone = Dam::DropZone.create!(tenant: tenant, owner: writer, name: "Zone", preset_tags: [ "Dropped" ])

      id = announce(tag_names: [ "beach", "Summer" ], collection_id: collection.id, drop_zone_id: zone.id)
      expect { send_checksum(id) }.not_to change(Dam::Asset, :count)

      expect(json).to include("status" => "done", "duplicate" => true, "asset_id" => existing.id)
      expect(existing.reload.tag_names).to contain_exactly("Beach", "Summer", "Dropped")
      expect(existing.user).to eq(owner)
      expect(collection.assets).to eq([ existing ])
      expect(zone.assets).to eq([ existing ])
    end

    it "goes on with the upload when the checksum is another" do
      create_asset(owner)
      send_checksum(id = announce, Digest::MD5.base64digest("other"))
      expect(json).to include("status" => "receiving", "duplicate" => false)
      expect(Dam::AssetUpload.find(id)).to be_receiving
    end

    it "doesn't put an asset in a drop zone that refuses its type" do
      create_asset(owner)
      zone = Dam::DropZone.create!(tenant: tenant, owner: writer, name: "Zone", accepted_file_types: [ "video" ])
      send_checksum(announce(drop_zone_id: zone.id))
      expect(json).to include("status" => "failed", "error" => "This drop zone doesn't take image files.")
      expect(zone.assets).to be_empty
    end

    it "finds the duplicate when the file arrives without a checksum" do
      existing = create_asset(owner)
      id = announce(tag_names: [ "Summer" ])
      expect { send_file(id) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("status" => "done", "duplicate" => true, "asset_id" => existing.id)
      expect(existing.reload.tag_names).to eq([ "Summer" ])
      expect(Dam::AssetUpload.find(id).pieces.path).not_to exist
    end

    it "takes a duplicate out of the recycle bin, once the file itself has arrived" do
      existing = create_asset(owner)
      existing.soft_delete!
      id = announce
      send_checksum(id)
      expect(json["status"]).to eq("receiving")
      expect(existing.reload.deleted_at).to be_present

      send_file(id)
      expect(json).to include("duplicate" => true, "asset_id" => existing.id)
      expect(existing.reload).to have_attributes(deleted_at: nil, purge_after: nil)
    end

    it "stores the file again when the old one is about to be purged, or is missing from storage" do
      create_asset(owner).tap(&:soft_delete!).update!(purge_after: 1.minute.ago)
      missing = create_asset(owner)
      missing.file.blob.service.delete(missing.file.blob.key)

      expect { send_file(announce) }.to change(Dam::Asset, :count).by(1)
      expect(json["duplicate"]).to be(false)
    end

    it "never looks in another tenant" do
      create_asset(create_user(create_tenant("Other")))
      id = announce
      expect(json["checksum_wanted"]).to be(false)
      send_checksum(id)
      expect(json["status"]).to eq("receiving")
      send_file(id)
      expect(json["duplicate"]).to be(false)
    end
  end

  it "answers POST /assets with the asset that has the file" do
    post "/api/v1/assets", params: { asset: { name: "first", file: png_upload } }, headers: headers
    expect(response).to have_http_status(:created)
    expect(json["duplicate"]).to be(false)
    first = json["id"]

    post "/api/v1/assets", params: { asset: { name: "second", file: png_upload("b.png"), tag_names: [ "New" ] } }, headers: headers
    expect(response).to have_http_status(:ok)
    expect(json).to include("id" => first, "name" => "first", "duplicate" => true)
    expect(Dam::Asset.sole.tag_names).to eq([ "New" ])
  end

  it "adds the asset to a drop zone once, however often its file is dropped there" do
    existing = create_asset(owner)
    zone = Dam::DropZone.create!(tenant: tenant, owner: writer, name: "Zone", preset_tags: [ "Dropped" ])
    2.times { post "/api/v1/drop_zones/#{zone.id}/upload", params: { file: png_upload }, headers: headers }
    expect(response).to have_http_status(:ok)
    expect(json["uploaded_files"].sole).to include("duplicate" => true, "asset" => include("id" => existing.id))
    expect(zone.drop_zone_files.count).to eq(1)
    expect(existing.reload.tag_names).to eq([ "Dropped" ])
  end

  it "still lets a drop zone refuse a type, leaving the asset alone" do
    existing = create_asset(owner)
    zone = Dam::DropZone.create!(tenant: tenant, owner: writer, name: "Zone", accepted_file_types: [ "video" ])
    post "/api/v1/drop_zones/#{zone.id}/upload", params: { file: png_upload }, headers: headers
    expect(response).to have_http_status(:unprocessable_entity)
    expect(Dam::Asset.all).to eq([ existing ])
  end

  describe "watched folders" do
    around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

    let(:folder) do
      Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: @dir, active: true, scan_frequency_value: 5,
                                 scan_frequency_unit: "minutes", max_file_size_bytes: 10.megabytes, auto_tags: "Scanned")
    end
    let(:path) { File.join(@dir, "copy.png").tap { |file| File.binwrite(file, png) } }

    def scan
      Dam::WatchedFolderScanJob.perform_now(folder.id)
      folder.folder_scans.order(:id).last
    end

    it "removes a duplicate, tags its asset and counts it as skipped" do
      existing = create_asset(owner)
      file = path
      expect(scan).to have_attributes(files_processed: 0, files_skipped: 1, errors_count: 0)
      expect(File.exist?(file)).to be(false)
      expect(Dam::Asset.sole).to eq(existing)
      expect(existing.reload.tag_names).to eq([ "Scanned" ])
      expect(Dam::WatchFolderNotification.find_by!(type: "duplicate_removed").message).to eq('copy.png wasn\'t added again: the library has it as "photo.png"')
    end

    it "remembers a duplicate it leaves in place until the file changes or the asset is gone for good" do
      allow(Dam.config).to receive(:watched_folder_keep_originals).and_return(true)
      existing = create_asset(owner)
      path
      scan
      expect(File.exist?(path)).to be(true)
      expect(Dam::WatchFolderNotification.where(type: "duplicate_removed")).to be_empty

      # Deleting the asset isn't undone by the next scan, which doesn't read the file again.
      existing.soft_delete!
      expect(Dam::Deduplication).not_to receive(:add)
      expect(scan).to have_attributes(files_skipped: 1, errors_count: 0)
      RSpec::Mocks.space.proxy_for(Dam::Deduplication).reset

      existing.destroy!
      expect(scan).to have_attributes(files_processed: 1)

      File.binwrite(path, png + "changed")
      expect(Dam::WatchedFolderDuplicate.remembered?(folder, path)).to be(false)
    end
  end

  it "fills in the checksum and size of assets that were there before" do
    asset = create_asset(owner)
    asset.update_columns(file_checksum: nil, file_byte_size: nil)
    Dam::Asset.copy_file_facts!
    expect(asset.reload).to have_attributes(file_checksum: md5, file_byte_size: png.bytesize)
  end

  it "leaves image edits alone" do
    existing = create_asset(owner)
    post "/api/v1/assets/#{existing.id}/derivatives", params: { derivative: { operations: {} } }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(Dam::Asset.count).to eq(2)
  end
end

# Real connections and commits, so the lock is the one production takes.
RSpec.describe Dam::Deduplication, "with two copies arriving together" do
  self.use_transactional_tests = false

  it "stores one" do
    tenant = create_tenant("Race #{SecureRandom.hex(4)}")
    user = create_user(tenant)
    # Without the lock held until the file is stored, the second would find no file yet.
    service = ActiveStorage::Blob.service
    allow(service).to receive(:upload).and_wrap_original { |upload, *args, **opts| sleep 0.3 and upload.call(*args, **opts) }

    results = Array.new(3) do |i|
      Thread.new do
        Dam::Asset.connection_pool.with_connection do
          asset = Dam::Asset.new(name: "#{i}.png", tenant: tenant, user: user)
          asset.file.attach(io: StringIO.new(DamSpecHelpers::PNG), filename: "#{i}.png", content_type: "image/png")
          described_class.add(asset)
        end
      end
    end.map(&:value)

    expect(results.map(&:duplicate?)).to contain_exactly(false, true, true)
    expect(results.map { |result| result.asset.id }.uniq.size).to eq(1)
  ensure
    Dam::Asset.where(tenant: tenant).find_each do |asset|
      %i[file thumbnail preview].each { |name| asset.public_send(name).purge }
      asset.destroy!
    end
    user&.destroy!
    tenant&.destroy!
  end
end
