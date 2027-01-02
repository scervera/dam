require "rails_helper"

RSpec.describe "Document versions" do
  let(:tenant) { create_tenant }
  let(:owner) { create_user(tenant, role: "owner") }
  let(:ana) { create_user(tenant) }
  let(:ben) { create_user(tenant) }
  let(:viewer) { create_user(tenant, role: "viewer") }
  let(:first) { DesignFiles.pdf }
  let(:second) { "#{first}% second\n" }
  let(:third) { "#{first}% third\n" }
  let!(:document) { create_document(ana) }

  around do |example|
    Dir.mktmpdir do |dir|
      root = Dam.config.upload_root
      Dam.config.upload_root = dir
      example.run
    ensure
      Dam.config.upload_root = root
    end
  end

  before { allow(Dam.config).to receive(:soft_delete_enabled).and_return(-> { true }) }

  def json = response.parsed_body

  def create_document(user, name: "Brochure.pdf", body: first, type: "application/pdf")
    Dam.current_tenant = tenant
    asset = Dam::Asset.new(name: name, tenant: tenant, user: user)
    asset.file.attach(io: StringIO.new(body), filename: name, content_type: type)
    asset.save!
    Dam::Asset.find(asset.id)
  end

  def api(verb, path, user, **params) = public_send(verb, "/api/v1#{path}", params: params.presence, headers: auth(user), as: :json)

  def announce(user, body, asset: document, **attrs)
    api(:post, "/uploads", user, upload: { filename: "Brochure.pdf", byte_size: body.bytesize, content_type: "application/pdf",
                                           check_in_asset_id: asset.id, **attrs })
    json["id"]
  end

  def send_file(user, id, body)
    put "/api/v1/uploads/#{id}/piece?offset=0", params: body, headers: auth(user).merge("CONTENT_TYPE" => "application/octet-stream")
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { api(:post, "/uploads/#{id}/finish", user) }
    api(:get, "/uploads/#{id}", user)
  end

  def check_in(user, body, **attrs) = send_file(user, announce(user, body, **attrs), body)

  def versions(user = viewer)
    api(:get, "/assets/#{document.id}/versions", user)
    json["versions"]
  end

  def file_of(asset = document) = Dam::Asset.find(asset.id).file.download

  def stream(user, version = nil)
    get "/api/v1/assets/#{document.id}/stream#{"?version=#{version}" if version}", headers: auth(user)
    response.body.b
  end

  describe "checking out" do
    it "is refused for a document that went to the recycle bin just before" do
      loaded = Dam::Asset.find(document.id)
      document.soft_delete!
      expect { Dam::DocumentVersions.check_out(loaded, ben) }.to raise_error(Dam::DocumentVersions::Refused) { |refused| expect(refused.code).to eq(:deleted) }
      expect(document.reload).not_to be_checked_out
    end

    it "shows who has the document and since when, in the asset and in lists" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      expect(response).to have_http_status(:ok)
      expect(json).to include("versionable" => true, "version" => 1, "checked_out_by" => { "id" => ben.id }, "checked_out_version" => 1)

      api(:get, "/assets", viewer)
      expect(json["data"].sole["attributes"]).to include("version" => 1, "checked_out_by" => { "id" => ben.id }, "checked_out_at" => be_present)
    end

    it "is for one person at a time; the same person may ask twice" do
      2.times { api(:post, "/assets/#{document.id}/check_out", ben) }
      expect(response).to have_http_status(:ok)
      api(:post, "/assets/#{document.id}/check_out", ana)
      expect(response).to have_http_status(:conflict)
      expect(json).to include("code" => "checked_out", "checked_out_by" => { "id" => ben.id })
    end

    it "is for editors, and for documents and design files" do
      api(:post, "/assets/#{document.id}/check_out", viewer)
      expect(response).to have_http_status(:forbidden)

      photo = create_asset(ana)
      api(:post, "/assets/#{photo.id}/check_out", ana)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["code"]).to eq("not_versionable")

      psd = create_document(ana, name: "Poster.psd", body: DesignFiles.psd, type: "image/vnd.adobe.photoshop")
      api(:post, "/assets/#{psd.id}/check_out", ana)
      expect(response).to have_http_status(:ok)
    end

    it "is released by whoever has it, or an admin or owner" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      api(:post, "/assets/#{document.id}/release", ana)
      expect(response).to have_http_status(:forbidden)
      api(:post, "/assets/#{document.id}/release", ben)
      expect(json).to include("checked_out_by" => nil, "checked_out_at" => nil)

      api(:post, "/assets/#{document.id}/check_out", ben)
      api(:post, "/assets/#{document.id}/release", owner)
      expect(json["checked_out_by"]).to be_nil
    end

    it "keeps everyone from deleting the document, admins included, until it's released" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      [ ana, owner ].each do |user|
        api(:delete, "/assets/#{document.id}", user)
        expect(response).to have_http_status(:conflict)
        expect(json).to include("code" => "checked_out", "checked_out_by" => { "id" => ben.id })
      end
      expect(document.reload.deleted_at).to be_nil

      api(:post, "/assets/#{document.id}/release", owner)
      api(:delete, "/assets/#{document.id}", ana)
      expect(response).to have_http_status(:ok)
      expect(document.reload.deleted_at).to be_present
    end
  end

  describe "checking in" do
    it "makes the file the latest version, keeps the old one, and releases the checkout" do
      document.add_tag("Spring")
      api(:post, "/assets/#{document.id}/check_out", ben)
      check_in(ben, second, note: "New prices")
      expect(json).to include("status" => "done", "asset_id" => document.id, "version" => 2, "duplicate" => false)

      api(:get, "/assets/#{document.id}", viewer)
      expect(json).to include("version" => 2, "checked_out_by" => nil, "name" => "Brochure.pdf", "user" => { "id" => ana.id },
                              "checksum" => Digest::MD5.base64digest(second), "byte_size" => second.bytesize)
      expect(json["tags"].pluck("name")).to eq([ "Spring" ])
      expect(file_of).to eq(second.b)

      expect(versions.map { _1.slice("number", "current", "user", "note", "byte_size") }).to eq([
        { "number" => 2, "current" => true, "user" => { "id" => ben.id }, "note" => "New prices", "byte_size" => second.bytesize },
        { "number" => 1, "current" => false, "user" => { "id" => ana.id }, "note" => nil, "byte_size" => first.bytesize }
      ])
      expect(Time.iso8601(json["versions"].last["created_at"])).to be_within(1).of(document.created_at)
    end

    it "lists version 1 of a document that was never changed" do
      expect(versions.sole).to include("number" => 1, "current" => true, "filename" => "Brochure.pdf", "user" => { "id" => ana.id })
      expect(Dam::AssetVersion.count).to eq(0)
    end

    it "keeps every version's file through several check-ins" do
      check_in(ana, second)
      check_in(ben, third)
      expect(versions.pluck("number")).to eq([ 3, 2, 1 ])
      expect([ 1, 2, 3, nil ].map { |number| stream(viewer, number) }).to eq([ first, second, third, third ].map(&:b))
    end

    it "is refused while someone else has it, before any bytes are sent and again at the end" do
      id = announce(ana, second)
      api(:post, "/assets/#{document.id}/check_out", ben)
      announce(ana, second)
      expect(response).to have_http_status(:conflict)
      expect(json).to include("code" => "checked_out", "checked_out_by" => { "id" => ben.id })

      expect { send_file(ana, id, second) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("status" => "failed", "error_code" => "checked_out")
      expect(file_of).to eq(first.b)
      expect(document.reload).to be_checked_out_by(ben)
    end

    it "is refused when someone checked it out while the file was being stored" do
      id = announce(ana, second)
      allow(ActiveStorage::Blob).to receive(:create_and_upload!).and_wrap_original do |original, **args|
        original.call(**args).tap { Dam::DocumentVersions.check_out(Dam::Asset.find(document.id), ben) }
      end
      expect { send_file(ana, id, second) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("status" => "failed", "error_code" => "checked_out")
      expect(file_of).to eq(first.b)
    end

    it "needs the document's filename, and names it in the warning" do
      [ "Brochure-final.pdf", "Brochure (1).pdf", "Brochure.docx" ].each do |filename|
        announce(ana, second, filename: filename)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to include("code" => "filename_mismatch", "expected_filename" => "Brochure.pdf")
        expect(json["error"]).to include("must match the original, \"Brochure.pdf\"")
      end
      expect(Dam::AssetUpload.count).to eq(0)
    end

    it "takes the filename in any case, with accents encoded either way" do
      accented = create_document(ana, name: "Café Menü.pdf".unicode_normalize(:nfc), body: third)
      check_in(ana, second, asset: accented, filename: "café menü.PDF".unicode_normalize(:nfd))
      expect(json).to include("status" => "done", "version" => 2)
    end

    it "takes the name a renamed document is downloaded with, or its original filename" do
      document.update!(name: "Spring brochure")
      get "/api/v1/assets/#{document.id}/stream", headers: auth(ana)
      expect(response.headers["Content-Disposition"]).to include('filename="Spring brochure.pdf"')

      check_in(ana, second, filename: "Spring brochure.pdf")
      expect(json["version"]).to eq(2)
      check_in(ana, third, filename: "Brochure.pdf")
      expect(json["version"]).to eq(3)
      expect(Dam::Asset.find(document.id)).to have_attributes(name: "Spring brochure", filename: "Brochure.pdf")
    end

    it "says when a newer version arrived since the sender's, and goes on when they insist" do
      check_in(ben, second)
      announce(ana, third, base_version: 1)
      expect(response).to have_http_status(:conflict)
      expect(json).to include("code" => "newer_version", "current_version" => 2)
      check_in(ana, third, base_version: 2)
      expect(json["version"]).to eq(3)
    end

    it "only releases the checkout when the file hasn't changed" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      expect { check_in(ben, first) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("status" => "done", "duplicate" => true, "version" => 1)
      expect(document.reload).not_to be_checked_out
      expect(versions.size).to eq(1)
      expect(file_of).to eq(first.b)
    end

    it "finds an unchanged file from its checksum, without sending it" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      id = announce(ben, first)
      expect(json["checksum_wanted"]).to be(true)
      api(:post, "/uploads/#{id}/checksum", ben, checksum: Digest::MD5.base64digest(first))
      expect(json).to include("status" => "done", "duplicate" => true, "version" => 1, "asset_id" => document.id)
      expect(document.reload).not_to be_checked_out

      id = announce(ben, second)
      expect(json["checksum_wanted"]).to be(false)
      api(:post, "/uploads/#{id}/checksum", ben, checksum: Digest::MD5.base64digest(second))
      expect(json["status"]).to eq("receiving")
    end

    it "refuses a damaged file, one that isn't a document, and a viewer" do
      psd = create_document(ana, name: "Poster.psd", body: DesignFiles.psd, type: "image/vnd.adobe.photoshop")
      send_file(ana, announce(ana, "not a picture", asset: psd, filename: "Poster.psd"), "not a picture")
      expect(json).to include("status" => "failed", "error_code" => "invalid_file")

      png = DamSpecHelpers::PNG
      expect { send_file(ana, announce(ana, png), png) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("status" => "failed", "error_code" => "invalid_file")
      expect(file_of).to eq(first.b)
      expect(Dam::AssetVersion.count).to eq(0)

      announce(viewer, second)
      expect(response).to have_http_status(:forbidden)
    end

    it "fails when the document is deleted before the file arrives" do
      id = announce(ana, second)
      document.soft_delete!
      send_file(ana, id, second)
      expect(json).to include("status" => "failed", "error_code" => "deleted")
    end

    it "remakes the thumbnail, and leaves tags and faces alone" do
      perform_enqueued_jobs(only: [ Dam::PdfPreviewJob, Dam::ThumbnailGenerationJob ]) { document.enqueue_thumbnail_generation }
      old = document.reload.thumbnail.blob
      allow(Dam).to receive(:ai_tagging_enabled?).and_return(true)

      check_in(ana, second)
      expect(document.reload.thumbnail).not_to be_attached
      expect(versions.last["thumbnail_url"]).to include(old.filename.to_s)

      perform_enqueued_jobs(only: [ Dam::NewVersionJob, Dam::PdfPreviewJob ])
      expect(Dam::Asset.find(document.id).thumbnail.blob).not_to eq(old)
      expect(Dam::AssetVersion.find_by!(number: 1).thumbnail.blob).to eq(old)
      [ Dam::Asset.find(document.id), Dam::AssetVersion.find_by!(number: 1) ].each do |record|
        expect(Vips::Image.new_from_buffer(record.thumbnail.download, "").width).to eq(200)
      end
      expect(Dam::Ai::AutoTaggingJob).not_to have_been_enqueued
      expect(Dam::Ai::FaceDetectionJob).not_to have_been_enqueued
    end

    it "reads a new size from a Photoshop file, without tagging it" do
      psd = create_document(ana, name: "Poster.psd", body: DesignFiles.psd, type: "image/vnd.adobe.photoshop")
      allow(Dam).to receive(:ai_tagging_enabled?).and_return(true)
      check_in(ana, DesignFiles.psd(width: 90, height: 30), asset: psd, filename: "Poster.psd", content_type: "image/vnd.adobe.photoshop")
      perform_enqueued_jobs(only: Dam::NewVersionJob)
      psd = Dam::Asset.find(psd.id)
      expect([ psd.image_width, psd.image_height ]).to eq([ 90, 30 ])
      expect(Vips::Image.new_from_buffer(psd.preview.download, "").width).to eq(90)
      expect(Dam::Ai::AutoTaggingJob).not_to have_been_enqueued
    end

    it "doesn't put a late picture of the old file on the new version" do
      stale = Dam::Asset.find(document.id)
      stale.file.blob
      check_in(ana, second)
      expect { stale.generate_thumbnail }.not_to change(ActiveStorage::Blob, :count)
      expect(Dam::Asset.find(document.id).thumbnail).not_to be_attached
    end

    it "is the only way to replace a document's file" do
      file = Rack::Test::UploadedFile.new(StringIO.new(second), "application/pdf", original_filename: "Brochure.pdf")
      patch "/api/v1/assets/#{document.id}", params: { asset: { file: file } }, headers: auth(ana)
      expect(response).to have_http_status(:unprocessable_content)
      expect(file_of).to eq(first.b)
    end
  end

  describe "older versions" do
    before { check_in(ana, second) }

    it "download under a name that says which they are" do
      stream(viewer, 1)
      expect(response.headers["Content-Disposition"]).to include("filename*=UTF-8''Brochure%20%28v1%29.pdf")
      stream(viewer, 9)
      expect(response).to have_http_status(:not_found)

      get "/api/v1/assets/#{document.id}/stream_url?version=1", headers: auth(viewer)
      if S3Storage.enabled?
        expect(json["url"]).to include("v1")
      else
        get json["url"].delete_prefix(Dam::AssetUrls.host)
        expect(response.body.b).to eq(first.b)
      end
    end

    it "are restored as a new latest version, sharing the stored file" do
      expect { api(:post, "/assets/#{document.id}/versions/1/restore", ben) }.not_to change(ActiveStorage::Blob, :count)
      expect(json).to include("version" => 3, "checksum" => Digest::MD5.base64digest(first))
      expect(versions.first).to include("number" => 3, "restored_from" => 1, "user" => { "id" => ben.id })
      expect(stream(viewer)).to eq(first.b)

      # Deleting one of the two leaves the file for the other.
      perform_enqueued_jobs { api(:delete, "/assets/#{document.id}/versions/1", owner) }
      expect(response).to have_http_status(:no_content)
      expect(versions.pluck("number")).to eq([ 3, 2 ])
      expect(stream(viewer)).to eq(first.b)
    end

    it "can't be restored while someone else has the document, or by viewers, or when already the latest" do
      api(:post, "/assets/#{document.id}/versions/1/restore", viewer)
      expect(response).to have_http_status(:forbidden)
      api(:post, "/assets/#{document.id}/versions/2/restore", ana)
      expect(json["code"]).to eq("current_version")
      api(:post, "/assets/#{document.id}/check_out", ben)
      api(:post, "/assets/#{document.id}/versions/1/restore", ana)
      expect(json["code"]).to eq("checked_out")
    end

    it "leave a checkout of one's own in place, and say so when it's checked in" do
      api(:post, "/assets/#{document.id}/check_out", ben)
      api(:post, "/assets/#{document.id}/versions/1/restore", ben)
      expect(json).to include("version" => 3, "checked_out_by" => { "id" => ben.id }, "checked_out_version" => 2)
      announce(ben, third)
      expect(json).to include("code" => "newer_version", "current_version" => 3)
    end

    it "are deleted for good by admins and owners, but never the latest" do
      api(:delete, "/assets/#{document.id}/versions/1", ana)
      expect(response).to have_http_status(:forbidden)
      api(:delete, "/assets/#{document.id}/versions/2", owner)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["code"]).to eq("current_version")

      key = Dam::AssetVersion.find_by!(number: 1).file.blob.key
      perform_enqueued_jobs { api(:delete, "/assets/#{document.id}/versions/1", owner) }
      expect(ActiveStorage::Blob.service.exist?(key)).to be(false)
      check_in(ana, third)
      expect(versions.pluck("number")).to eq([ 3, 2 ])
    end

    it "lead an upload of the same file to the document" do
      api(:post, "/uploads", ben, upload: { filename: "old copy.pdf", byte_size: first.bytesize })
      expect(json["checksum_wanted"]).to be(true)
      api(:post, "/uploads/#{json["id"]}/checksum", ben, checksum: Digest::MD5.base64digest(first))
      expect(json).to include("status" => "done", "duplicate" => true, "asset_id" => document.id, "version" => 1)
      expect(stream(viewer)).to eq(second.b)
    end

    it "go to the recycle bin and back with the document, and are deleted with it" do
      api(:post, "/assets/#{document.id}/versions/1/restore", ana)
      keys = ActiveStorage::Blob.pluck(:key)
      api(:delete, "/assets/#{document.id}", ana)
      api(:post, "/assets/#{document.id}/restore", ana)
      expect(versions.pluck("number")).to eq([ 3, 2, 1 ])

      document.reload.soft_delete!
      document.update!(purge_after: 1.minute.ago)
      perform_enqueued_jobs { Dam::PurgeAssetJob.perform_later(document.id) }
      expect(Dam::AssetVersion.count).to eq(0)
      expect(ActiveStorage::Blob.count).to eq(0)
      expect(keys.map { |key| ActiveStorage::Blob.service.exist?(key) }).to all(be(false))
    end

    it "belong to their tenant" do
      stranger = create_user(create_tenant("Other"), role: "admin")
      api(:get, "/assets/#{document.id}/versions", stranger)
      expect(response).to have_http_status(:not_found)
      api(:post, "/uploads", stranger, upload: { filename: "Brochure.pdf", byte_size: 10, check_in_asset_id: document.id })
      expect(response).to have_http_status(:not_found)
    rescue ActiveRecord::RecordNotFound
      nil # The dummy app leaves this to Rails, which answers 404.
    end
  end

  describe "network drops" do
    let(:folder) do
      Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: Dir.mktmpdir, active: true, network_drops: true,
                                 scan_frequency_value: 5, scan_frequency_unit: "minutes", max_file_size_bytes: 10.megabytes)
    end

    before { allow(Dam.config).to receive(:drop_root).and_return(Dir.mktmpdir) }

    def drop(user, name, body)
      path = File.join(folder.drop_dir_for(user), name)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, body)
      Dam::WatchedFolderScanJob.perform_now(folder.id)
      path
    end

    it "become a new version when the person has the document checked out" do
      Dam::DocumentVersions.check_out(document, ben)
      path = nil
      expect { path = drop(ben, "brochure.pdf", second) }.not_to change(Dam::Asset, :count)
      expect(File).not_to exist(path)
      expect(versions.first).to include("number" => 2, "user" => { "id" => ben.id })
      expect(document.reload).not_to be_checked_out
      notification = folder.watch_folder_notifications.find_by!(type: "document_checked_in")
      expect(notification.message).to eq("brochure.pdf is now version 2 of \"Brochure.pdf\"")
      expect(folder.watch_folder_notifications.where(type: "file_imported")).to be_empty
    end

    it "release the checkout when the file hasn't changed" do
      Dam::DocumentVersions.check_out(document, ben)
      expect { drop(ben, "Brochure.pdf", first) }.not_to change(ActiveStorage::Blob, :count)
      expect(document.reload).not_to be_checked_out
      expect(folder.watch_folder_notifications.find_by!(type: "document_checked_in").message).to include("hasn't changed")
    end

    it "are separate files otherwise" do
      Dam::DocumentVersions.check_out(document, ben)
      expect { drop(ana, "Brochure.pdf", second) }.to change(Dam::Asset, :count).by(1)
      expect { drop(ben, "Brochure-final.pdf", third) }.to change(Dam::Asset, :count).by(1)
      expect(document.reload).to have_attributes(current_version: 1, checked_out_by: ben)
    end
  end

  describe "asking which documents have a filename" do
    def same_names(user, *names)
      api(:post, "/uploads/same_names", user, filenames: names)
      json["documents"]&.map { |found| [ found["filename"], found["asset"]["id"] ] }
    end

    it "finds them whatever the case and accents, by the original name or the one they're downloaded with" do
      cafe = create_document(ana, name: "Café.pdf", body: third)
      document.update!(name: "Summer")
      expect(same_names(ben, "BROCHURE.PDF", "summer.pdf", "Cafe\u0301.pdf", "Other.pdf")).to contain_exactly(
        [ "BROCHURE.PDF", document.id ], [ "summer.pdf", document.id ], [ "Cafe\u0301.pdf", cafe.id ]
      )
      api(:get, "/assets/#{document.id}", ben)
      expect(json["download_filename"]).to eq("Summer.pdf")
    end

    it "lists every document with the name, and who has it checked out" do
      other = create_document(ben, body: second)
      Dam::DocumentVersions.check_out(other, ben)
      expect(same_names(ana, "Brochure.pdf").map(&:last)).to eq([ document.id, other.id ])
      expect(json["documents"].last["asset"]).to include("version" => 1, "checked_out_by" => { "id" => ben.id })
    end

    it "leaves out photos, deleted documents and other tenants'" do
      photo = create_asset(ana)
      document.update!(deleted_at: Time.current)
      expect(same_names(ana, photo.filename, photo.name, "Brochure.pdf")).to eq([])

      document.update!(deleted_at: nil)
      expect(same_names(create_user(create_tenant), "Brochure.pdf")).to eq([])
    end

    it "is for those who may upload, and has a limit" do
      same_names(viewer, "Brochure.pdf")
      expect(response).to have_http_status(:forbidden)
      same_names(ana, *Array.new(1001) { "#{_1}.pdf" })
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it "takes the note and starting version of a check-in that is announced again" do
    id = announce(ben, second, client_id: "a", note: "Old")
    expect(announce(ben, second, client_id: "a", note: "New", base_version: 1)).to eq(id)
    expect(Dam::AssetUpload.find(id)).to have_attributes(note: "New", base_version: 1)
  end
end
