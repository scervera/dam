require "rails_helper"
require "net/http"

# Uploads straight to a real S3-compatible bucket (Garage in CI; see spec/support/s3_storage.rb):
# signed part links, the bucket's ETags, joining the parts and removing a refused file.
# uploads_to_bucket_spec.rb covers the rest with the AWS SDK's stubbed responses.
RSpec.describe "Uploads straight to a real bucket", :s3_storage do
  let(:tenant) { create_tenant }
  let(:writer) { create_user(tenant) }
  let(:headers) { auth(writer) }
  let(:jpeg) { Vips::Image.gaussnoise(200, 200).cast(:uchar).jpegsave_buffer(Q: 95) }

  around do |example|
    Dir.mktmpdir do |dir|
      Dam.config.upload_root = dir
      Dam.config.upload_to_bucket = -> { true }
      example.run
    ensure
      Dam.config.upload_root = nil
      Dam.config.upload_to_bucket = -> { false }
    end
  end

  def json = response.parsed_body

  def announce(**attrs)
    post "/api/v1/uploads", params: { upload: { filename: "Beach.jpg", byte_size: jpeg.bytesize, content_type: "image/jpeg" }.merge(attrs) },
                            headers: headers, as: :json
  end

  # PUTs the bytes to the part's signed link, as a browser would, and returns the bucket's ETag.
  def send_part(id, bytes)
    post "/api/v1/uploads/#{id}/part_url", params: { part_number: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:ok), response.body
    url = URI(json["url"])
    answer = Net::HTTP.start(url.host, url.port, use_ssl: url.scheme == "https") { |http| http.send_request("PUT", url.request_uri, bytes) }
    expect(answer).to be_a(Net::HTTPSuccess), answer.body
    answer["ETag"]
  end

  def finish(id, etag)
    perform_enqueued_jobs(only: Dam::AssetUploadJob) do
      post "/api/v1/uploads/#{id}/finish", params: { parts: [ { part_number: 1, etag: etag } ] }, headers: headers, as: :json
    end
    Dam::AssetUpload.find(id)
  end

  def in_bucket?(key)
    S3Storage.client.head_object(bucket: S3Storage.bucket, key: key)
    true
  rescue Aws::S3::Errors::NotFound
    false
  end

  it "adds the file the bucket joined, in place" do
    announce
    expect(response).to have_http_status(:created), response.body
    expect(json["destination"]).to eq("bucket")

    upload = finish(json["id"], send_part(json["id"], jpeg))

    expect(upload.status).to eq("done"), upload.error
    blob = upload.asset.file.blob
    expect(blob).to have_attributes(key: upload.storage_key, byte_size: jpeg.bytesize, checksum: OpenSSL::Digest::MD5.base64digest(jpeg))
    expect(upload.asset.file.download).to eq(jpeg)
  end

  it "fails a file whose contents don't match its type, and removes it from the bucket" do
    announce
    upload = finish(json["id"], send_part(json["id"], Random.bytes(jpeg.bytesize)))

    expect(upload.status).to eq("failed")
    expect(in_bucket?(upload.storage_key)).to be(false)
  end

  it "checks a new version of a document in, and removes a file that can't be" do
    Dam.current_tenant = tenant
    document = Dam::Asset.new(name: "Brochure.pdf", tenant: tenant, user: writer)
    document.file.attach(io: StringIO.new(DesignFiles.pdf), filename: "Brochure.pdf", content_type: "application/pdf")
    document.save!
    second = "#{DesignFiles.pdf}% second"

    check_in = { filename: "Brochure.pdf", byte_size: second.bytesize, check_in_asset_id: document.id }
    announce(**check_in)
    expect(json["destination"]).to eq("bucket")
    upload = finish(json["id"], send_part(json["id"], second))
    expect(upload).to have_attributes(status: "done", version: 2, asset_id: document.id)
    expect(Dam::Asset.find(document.id).file.download).to eq(second.b)
    expect(Dam::AssetVersion.find_by!(number: 1).file.download).to eq(DesignFiles.pdf.b)

    announce(**check_in)
    late = json["id"]
    etag = send_part(late, second)
    Dam::DocumentVersions.check_out(Dam::Asset.find(document.id), create_user(tenant))
    upload = finish(late, etag)
    expect(upload).to have_attributes(status: "failed", error_code: "checked_out")
    expect(in_bucket?(upload.storage_key)).to be(false)
  end
end
