require "rails_helper"
require "aws-sdk-s3"
require "active_storage/service/s3_service"

RSpec.describe "Uploads straight to the bucket" do
  include ActiveSupport::Testing::TimeHelpers

  let(:tenant) { create_tenant }
  let(:writer) { create_user(tenant) }
  let(:headers) { auth(writer) }
  let(:jpeg) { Vips::Image.gaussnoise(200, 200).cast(:uchar).jpegsave_buffer(Q: 95) }
  # S3 as the AWS SDK fakes it: no network, and every request is recorded.
  let(:s3) do
    ActiveStorage::Service::S3Service.new(bucket: "library", region: "us-east-1", access_key_id: "key",
                                          secret_access_key: "secret", stub_responses: true).tap do |service|
      # Blobs record the service by name: borrow the test service's.
      service.name = ActiveStorage::Blob.service.name
    end
  end
  let(:client) { s3.client.client }

  around do |example|
    Dir.mktmpdir do |dir|
      Dam.config.upload_root = dir
      example.run
    ensure
      Dam.config.upload_root = nil
      Dam.config.upload_to_bucket = -> { false }
      Dam.config.upload_bucket_endpoint = nil
    end
  end

  before do
    allow(ActiveStorage::Blob).to receive(:service).and_return(s3)
    Dam.config.upload_to_bucket = -> { true }
    client.stub_responses(:create_multipart_upload, upload_id: "multi-1")
    client.stub_responses(:list_parts, parts: [], is_truncated: false)
    client.stub_responses(:head_object, content_length: jpeg.bytesize)
    client.stub_responses(:get_object, body: jpeg)
  end

  def json = response.parsed_body
  def requests(operation) = client.api_requests.select { |request| request[:operation_name] == operation }

  def announce(**attrs)
    post "/api/v1/uploads", params: { upload: { filename: "Beach.jpg", byte_size: jpeg.bytesize, content_type: "image/jpeg" }.merge(attrs) },
                            headers: headers, as: :json
  end

  def finish(id, parts) = post("/api/v1/uploads/#{id}/finish", params: { parts: parts }, headers: headers, as: :json)

  describe "a file the library already has" do
    let!(:existing) do
      Dam::Asset.new(name: "Beach", tenant: tenant, user: writer).tap do |asset|
        asset.file.attach(io: StringIO.new(jpeg), filename: "Beach.jpg", content_type: "image/jpeg")
        asset.save!
      end
    end

    it "drops the multipart upload when the checksum says so" do
      announce
      upload = Dam::AssetUpload.find(json["id"])
      post "/api/v1/uploads/#{upload.id}/checksum", params: { checksum: OpenSSL::Digest::MD5.base64digest(jpeg) }, headers: headers, as: :json
      expect(json).to include("status" => "done", "duplicate" => true, "asset_id" => existing.id)
      expect(requests(:abort_multipart_upload).sole[:params]).to include(key: upload.storage_key, upload_id: "multi-1")
    end

    it "deletes the second copy when it was sent anyway" do
      announce
      upload = Dam::AssetUpload.find(json["id"])
      # Blobs find the service by its name, which is the test service's.
      expect(existing.file.blob.service).to receive(:delete).with(upload.storage_key).once.and_call_original
      finish(upload.id, [ { part_number: 1, etag: '"e1"' } ])
      perform_enqueued_jobs(only: Dam::AssetUploadJob)
      expect(upload.reload).to have_attributes(status: "done", duplicate: true, asset: existing)
      expect(ActiveStorage::Blob.exists?(key: upload.storage_key)).to be(false)
    end
  end

  it "starts a multipart upload, signs a link per part, and adds the joined file" do
    announce(client_id: "beach-1")
    expect(response).to have_http_status(:created)
    expect(json).to include("destination" => "bucket", "piece_size" => Dam::AssetUpload::PART_SIZE, "received_bytes" => 0, "parts" => [])
    upload = Dam::AssetUpload.find(json["id"])
    expect(requests(:create_multipart_upload).sole[:params]).to include(bucket: "library", key: upload.storage_key, content_type: "image/jpeg")

    post "/api/v1/uploads/#{upload.id}/part_url", params: { part_number: 1 }, headers: headers, as: :json
    expect(json["url"]).to include("library", upload.storage_key, "partNumber=1", "uploadId=multi-1", "X-Amz-Signature")
    expect(Time.zone.parse(json["expires_at"])).to be_within(1.minute).of(15.minutes.from_now)

    post "/api/v1/uploads/#{upload.id}/part_url", params: { part_number: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json["code"]).to eq("invalid_part")

    # Announcing again resumes, with the parts the bucket has.
    client.stub_responses(:list_parts, parts: [ { part_number: 1, etag: '"e1"', size: jpeg.bytesize } ], is_truncated: false)
    announce(client_id: "beach-1")
    expect(json).to include("id" => upload.id, "received_bytes" => jpeg.bytesize,
                            "parts" => [ { "part_number" => 1, "etag" => '"e1"', "size" => jpeg.bytesize } ])

    finish(upload.id, [])
    expect(response).to have_http_status(:conflict)
    expect(json["code"]).to eq("incomplete")

    expect { finish(upload.id, [ { part_number: 1, etag: '"e1"' } ]) }.to have_enqueued_job(Dam::AssetUploadJob)
    expect(response).to have_http_status(:accepted)
    perform_enqueued_jobs(only: Dam::AssetUploadJob)

    expect(requests(:complete_multipart_upload).sole[:params]).to include(
      key: upload.storage_key, upload_id: "multi-1", multipart_upload: { parts: [ { part_number: 1, etag: '"e1"' } ] }
    )
    upload.reload
    expect(upload).to have_attributes(status: "done")
    blob = upload.asset.file.blob
    expect(blob).to have_attributes(key: upload.storage_key, byte_size: jpeg.bytesize, content_type: "image/jpeg",
                                    checksum: OpenSSL::Digest::MD5.base64digest(jpeg))
    expect(requests(:delete_object)).to be_empty
  end

  it "refuses pieces sent to this app" do
    announce
    put "/api/v1/uploads/#{json['id']}/piece?offset=0", params: jpeg, headers: headers.merge("CONTENT_TYPE" => "application/octet-stream")
    expect(response).to have_http_status(:conflict)
    expect(json["code"]).to eq("wrong_destination")
  end

  it "splits a large file into parts S3 takes" do
    expect(Dam::AssetUpload.new(byte_size: 40.megabytes)).to have_attributes(part_size: 16.megabytes, part_count: 3)
    huge = Dam::AssetUpload.new(byte_size: 1.terabyte)
    expect(huge.part_size).to eq((1.terabyte / 10_000.0).ceil)
    expect(huge.part_count).to eq(10_000)
  end

  it "fails a file whose contents don't match its type, and removes it from the bucket" do
    client.stub_responses(:get_object, body: Random.bytes(jpeg.bytesize))
    announce
    id = json["id"]
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(id, [ { part_number: 1, etag: '"e1"' } ]) }

    expect(Dam::AssetUpload.find(id)).to have_attributes(status: "failed", error: Dam::FileContents::MESSAGE)
    expect(requests(:delete_object).sole[:params][:key]).to eq(Dam::AssetUpload.find(id).storage_key)
    expect(Dam::Asset.count).to eq(0)
  end

  it "fails a file that isn't the size announced, or whose parts didn't all arrive" do
    client.stub_responses(:head_object, content_length: jpeg.bytesize - 1)
    announce(client_id: "short")
    short = json["id"]
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(short, [ { part_number: 1, etag: '"e1"' } ]) }
    expect(Dam::AssetUpload.find(short).error).to match(/isn't the size/)

    client.stub_responses(:complete_multipart_upload, "InvalidPart")
    client.stub_responses(:head_object, "NotFound")
    announce(client_id: "missing")
    missing = json["id"]
    perform_enqueued_jobs(only: Dam::AssetUploadJob) { finish(missing, [ { part_number: 1, etag: '"bad"' } ]) }
    expect(Dam::AssetUpload.find(missing).error).to eq("Some of the file didn't arrive. Send it again.")
    expect(requests(:abort_multipart_upload).map { _1[:params][:upload_id] }).to include("multi-1")
  end

  it "removes unfinished parts when an upload is cancelled or abandoned" do
    announce
    id = json["id"]
    delete "/api/v1/uploads/#{id}", headers: headers
    expect(response).to have_http_status(:no_content)
    expect(requests(:abort_multipart_upload).sole[:params]).to include(upload_id: "multi-1")

    announce(client_id: "abandoned")
    travel(4.days) { Dam::AssetUploadHousekeepingJob.perform_now }
    expect(requests(:abort_multipart_upload).size).to eq(2)
  end

  it "signs part links for the address browsers use" do
    Dam.config.upload_bucket_endpoint = "https://files.example.org"
    announce
    post "/api/v1/uploads/#{json['id']}/part_url", params: { part_number: 1 }, headers: headers, as: :json
    # Addressed as this app addresses the bucket (here virtual-hosted, as on AWS).
    expect(URI(json["url"]).host).to eq("library.files.example.org")
  end

  it "goes through this app when the bucket can't start an upload, or isn't allowed" do
    client.stub_responses(:create_multipart_upload, "AccessDenied")
    announce
    expect(json["destination"]).to eq("server")

    Dam.config.upload_to_bucket = -> { false }
    announce(client_id: "other")
    expect(json["destination"]).to eq("server")
  end
end
