require "rails_helper"

RSpec.describe "Uploads in pieces" do
  include ActiveSupport::Testing::TimeHelpers
  let(:tenant) { create_tenant }
  let(:writer) { create_user(tenant) }
  let(:headers) { auth(writer) }
  # A real photo, large enough to send in several pieces.
  let(:jpeg) { Vips::Image.gaussnoise(200, 200).cast(:uchar).jpegsave_buffer(Q: 95) }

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

  # On disk a finished file needs room twice while it's put in storage; in a bucket, once.
  def copies = S3Storage.enabled? ? 1 : 2

  def announce(user_headers = headers, **attrs)
    post "/api/v1/uploads", params: { upload: { filename: "Beach.jpg", byte_size: jpeg.bytesize, content_type: "image/jpeg" }.merge(attrs) },
                            headers: user_headers, as: :json
  end

  def send_piece(id, body, offset: 0, user_headers: headers)
    put "/api/v1/uploads/#{id}/piece?offset=#{offset}", params: body,
                                                        headers: user_headers.merge("CONTENT_TYPE" => "application/octet-stream")
  end

  def finish(id, user_headers: headers) = post("/api/v1/uploads/#{id}/finish", headers: user_headers)

  # Announces, sends and finishes a file; returns the upload's id.
  def upload_file(body: jpeg, **attrs)
    announce(byte_size: body.bytesize, **attrs)
    id = json["id"]
    send_piece(id, body)
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id) }
    id
  end

  it "takes a file in pieces, resumes after an interruption, and adds it in the background" do
    announce(name: "Beach day", description: "Low tide", tag_names: [ "Summer", " summer " ], image_width: 1600, image_height: 900)
    expect(response).to have_http_status(:created)
    expect(json).to include("status" => "receiving", "destination" => "server", "received_bytes" => 0,
                            "piece_size" => Dam::AssetUpload::MAX_PIECE, "asset_id" => nil)
    id = json["id"]

    send_piece(id, jpeg.byteslice(0, 1000))
    expect(json["received_bytes"]).to eq(1000)
    # The answer was lost, so the same piece comes again.
    send_piece(id, jpeg.byteslice(0, 1000))
    expect(response).to have_http_status(:conflict)
    expect(json).to include("code" => "wrong_offset", "received_bytes" => 1000)

    finish(id)
    expect(json).to include("code" => "incomplete", "received_bytes" => 1000)

    send_piece(id, jpeg.byteslice(1000..), offset: 1000)
    expect(json["received_bytes"]).to eq(jpeg.bytesize)
    expect { finish(id) }.to have_enqueued_job(Dam::AssetUploadJob).once
    expect(response).to have_http_status(:accepted)
    expect(json["status"]).to eq("finishing")
    # Asking twice starts it once.
    expect { finish(id) }.not_to have_enqueued_job(Dam::AssetUploadJob)

    perform_enqueued_jobs(only: Dam::AssetUploadJob)
    get "/api/v1/uploads/#{id}", headers: headers
    expect(json).to include("status" => "done", "received_bytes" => jpeg.bytesize)
    asset = Dam::Asset.find(json["asset_id"])
    expect(asset).to have_attributes(name: "Beach day", description: "Low tide", user: writer, tenant: tenant,
                                     image_width: 1600, image_height: 900)
    expect(asset.tag_names).to eq([ "Summer" ])
    expect(asset.file.download).to eq(jpeg)
    expect(asset.file.content_type).to eq("image/jpeg")
    expect(Dam::AssetUpload.find(id).pieces.path).not_to exist
  end

  it "resumes the same file when it is announced again, and starts a new upload once it's done" do
    announce(client_id: "beach-1")
    id = json["id"]
    send_piece(id, jpeg.byteslice(0, 500))

    announce(client_id: "beach-1")
    expect(response).to have_http_status(:ok)
    expect(json).to include("id" => id, "received_bytes" => 500)

    send_piece(id, jpeg.byteslice(500..), offset: 500)
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id) }
    announce(client_id: "beach-1")
    expect(response).to have_http_status(:created)
    expect(json["id"]).not_to eq(id)
  end

  it "refuses pieces that are too large or go past the announced size" do
    stub_const("Dam::AssetUpload::MAX_PIECE", 100)
    announce(byte_size: 150)
    id = json["id"]
    send_piece(id, "x" * 101)
    expect(response).to have_http_status(:content_too_large)
    expect(json["code"]).to eq("too_large")

    send_piece(id, "x" * 100)
    send_piece(id, "x" * 51, offset: 100)
    expect(response).to have_http_status(:content_too_large)
    get "/api/v1/uploads/#{id}", headers: headers
    expect(json["received_bytes"]).to eq(100)
  end

  it "goes by what a file contains, not its name" do
    id = upload_file(body: Random.bytes(2000), filename: "Holiday.jpg")
    get "/api/v1/uploads/#{id}", headers: headers
    expect(json["status"]).to eq("failed")
    expect(json["error"]).to eq(Dam::FileContents::MESSAGE)
    expect(Dam::Asset.count).to eq(0)
  end

  it "keeps to the server's size limit and free space before any bytes are sent" do
    ENV["DAM_MAX_FILE_SIZE_GB"] = "1"
    announce(byte_size: 2.gigabytes)
    expect(response).to have_http_status(:unprocessable_content)
    expect(json).to include("code" => "invalid", "error" => match(/over this server's limit/))
  ensure
    ENV.delete("DAM_MAX_FILE_SIZE_GB")
  end

  it "refuses a file there is no room for" do
    allow(Dam::AssetUpload).to receive(:free_bytes).and_return(Dam.config.upload_reserve_bytes.call + (copies * jpeg.bytesize) - 1)
    announce
    expect(response).to have_http_status(:insufficient_storage)
    expect(json["code"]).to eq("no_space")
  end

  it "counts what other unfinished uploads still have to send" do
    allow(Dam::AssetUpload).to receive(:free_bytes).and_return(Dam.config.upload_reserve_bytes.call + ((copies + 1) * jpeg.bytesize) - 1)
    announce(byte_size: jpeg.bytesize, client_id: "a")
    expect(response).to have_http_status(:created)

    announce(byte_size: jpeg.bytesize, client_id: "b")
    expect(response).to have_http_status(:insufficient_storage)

    send_piece(Dam::AssetUpload.find_by(client_id: "a").id, jpeg)
    announce(byte_size: jpeg.bytesize, client_id: "b")
    expect(response).to have_http_status(:created)
  end

  # With S3 storage Active Storage never loads DiskService: naming it raised NameError (a 500).
  it "starts an upload to this server when storage isn't on disk, counting the file once" do
    hide_const("ActiveStorage::Service::DiskService")
    allow(ActiveStorage::Blob).to receive(:service).and_return(Object.new)
    allow(Dam::AssetUpload).to receive(:free_bytes).and_return(Dam.config.upload_reserve_bytes.call + jpeg.bytesize)
    announce
    expect(response).to have_http_status(:created)
    expect(json["destination"]).to eq("server")
  end

  it "lets only those who can add assets upload, and keeps uploads to their sender" do
    viewer = create_user(tenant, role: "viewer")
    announce(auth(viewer))
    expect(response).to have_http_status(:forbidden)

    announce
    id = json["id"]
    other = auth(create_user(tenant))
    send_piece(id, jpeg, user_headers: other)
    expect(response).to have_http_status(:not_found)
    get "/api/v1/uploads/#{id}", headers: other
    expect(response).to have_http_status(:not_found)
    expect(Dam::AssetUpload.find(id).pieces.received_bytes).to eq(0)
  end

  it "uploads into a drop zone for its owner and subscribers, with its tags and file types" do
    owner = create_user(tenant)
    drop_zone = Dam::DropZone.create!(tenant: tenant, owner: owner, name: "Press", preset_tag_names: [ "Press kit" ],
                                      accepted_file_types: [ "image" ])
    viewer = create_user(tenant, role: "viewer")

    announce(auth(viewer), drop_zone_id: drop_zone.id)
    expect(response).to have_http_status(:forbidden)

    drop_zone.subscribe_user!(viewer)
    announce(auth(viewer), drop_zone_id: drop_zone.id)
    id = json["id"]
    send_piece(id, jpeg, user_headers: auth(viewer))
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id, user_headers: auth(viewer)) }

    asset = Dam::Asset.find(Dam::AssetUpload.find(id).asset_id)
    expect(drop_zone.drop_zone_files.sole).to have_attributes(asset: asset, uploaded_by: viewer)
    expect(asset.reload.tag_names).to include("Press kit")

    # A subscriber who may not tag gets the drop zone's tags, not tags of their own.
    announce(auth(viewer), drop_zone_id: drop_zone.id, tag_names: [ "Mine" ])
    expect(response).to have_http_status(:forbidden)
    expect(Dam::Tag.where(name: "Mine")).to be_empty

    drop_zone.update!(accepted_file_types: [ "video" ])
    announce(auth(owner), drop_zone_id: drop_zone.id)
    id = json["id"]
    send_piece(id, jpeg, user_headers: auth(owner))
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id, user_headers: auth(owner)) }
    expect(Dam::AssetUpload.find(id)).to have_attributes(status: "failed", error: "This drop zone doesn't take image files.")
  end

  it "uploads a PDF into a drop zone that takes documents" do
    owner = create_user(tenant)
    pdf = DesignFiles.pdf
    drop_zone = Dam::DropZone.create!(tenant: tenant, owner: owner, name: "Press", accepted_file_types: [ "document" ])

    announce(auth(owner), drop_zone_id: drop_zone.id, filename: "Flyer.pdf", byte_size: pdf.bytesize, content_type: "application/pdf")
    id = json["id"]
    send_piece(id, pdf, user_headers: auth(owner))
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id, user_headers: auth(owner)) }

    expect(Dam::AssetUpload.find(id)).to have_attributes(status: "done", error: nil)
    expect(drop_zone.drop_zone_files.sole.asset).to be_pdf
  end

  it "adds the asset to one of the sender's collections" do
    collection = Dam::Collection.create!(tenant: tenant, user: writer, name: "Summer", is_public: false)
    id = upload_file(collection_id: collection.id)
    expect(collection.assets).to contain_exactly(Dam::Asset.find(Dam::AssetUpload.find(id).asset_id))

    theirs = Dam::Collection.create!(tenant: tenant, user: create_user(tenant), name: "Theirs", is_public: false)
    announce(collection_id: theirs.id)
    expect(response).to have_http_status(:not_found)
  end

  it "keeps tenants apart" do
    announce
    id = json["id"]
    stranger = create_user(create_tenant("Other"), role: "admin")
    get "/api/v1/uploads/#{id}", headers: auth(stranger)
    expect(response).to have_http_status(:not_found)

    drop_zone = Dam::DropZone.create!(tenant: tenant, owner: writer, name: "Press")
    announce(auth(stranger), drop_zone_id: drop_zone.id)
    expect(response).to have_http_status(:not_found)
  end

  it "cancels an upload and removes what arrived" do
    announce
    id = json["id"]
    send_piece(id, jpeg.byteslice(0, 100))
    path = Dam::AssetUpload.find(id).pieces.path
    expect(path).to exist

    delete "/api/v1/uploads/#{id}", headers: headers
    expect(response).to have_http_status(:no_content)
    expect(path).not_to exist
    expect(Dam::AssetUpload.exists?(id)).to be(false)
  end

  it "cleans up abandoned uploads and old finished ones" do
    announce(client_id: "abandoned")
    abandoned = Dam::AssetUpload.find(json["id"])
    send_piece(abandoned.id, jpeg.byteslice(0, 100))
    announce(client_id: "active")
    active = Dam::AssetUpload.find(json["id"])
    finished = Dam::AssetUpload.find(upload_file(client_id: "finished"))

    travel 4.days do
      send_piece(active.id, jpeg.byteslice(0, 100))
      expect(response).to have_http_status(:ok)
      Dam::AssetUploadHousekeepingJob.perform_now
    end
    expect(Dam::AssetUpload.exists?(abandoned.id)).to be(false)
    expect(abandoned.pieces.path).not_to exist
    expect(Dam::AssetUpload.exists?(active.id)).to be(true)
    expect(Dam::AssetUpload.exists?(finished.id)).to be(true)

    travel(8.days) { Dam::AssetUploadHousekeepingJob.perform_now }
    expect(Dam::AssetUpload.exists?(finished.id)).to be(false)
  end
end
