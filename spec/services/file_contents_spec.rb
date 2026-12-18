require "rails_helper"

RSpec.describe Dam::FileContents do
  def mismatch?(contents, type) = described_class.mismatch?(StringIO.new(contents.b + ("\0" * 600).b), type)

  it "accepts photos, video and audio whose contents are of the same kind" do
    expect(mismatch?(DamSpecHelpers::PNG, "image/png")).to be(false)
    # The contents may name another type of the same kind: a PNG called .jpg is still a photo.
    expect(mismatch?(DamSpecHelpers::PNG, "image/jpeg")).to be(false)
    # Audio and video share containers.
    expect(mismatch?("OggS\0", "audio/ogg")).to be(false)
    expect(mismatch?("\x1A\x45\xDF\xA3", "video/webm")).to be(false)
    expect(mismatch?("\0\0\0\x20ftypisom", "audio/mp4")).to be(false)
  end

  it "refuses a photo, video or audio type the contents don't bear out" do
    expect(mismatch?(Random.bytes(100), "image/jpeg")).to be(true)
    expect(mismatch?("%PDF-1.7\n", "video/quicktime")).to be(true)
    expect(mismatch?(DamSpecHelpers::PNG, "audio/mpeg")).to be(true)
  end

  it "goes by the name for formats Marcel can't recognise by their contents" do
    expect(mismatch?("FUJIFILMCCD-RAW 0201", "image/x-raw-fuji")).to be(false)
    expect(mismatch?("IIU\0", "image/x-raw-panasonic")).to be(false)
    expect(mismatch?("\xFF\xF1\x50\x80", "audio/aac")).to be(false)
  end

  it "leaves other types alone" do
    expect(mismatch?(Random.bytes(100), "application/pdf")).to be(false)
    expect(mismatch?("hello", "text/plain")).to be(false)
  end

  it "applies to whole-file uploads too", type: :request do
    tenant = create_tenant
    user = create_user(tenant)
    fake = Rack::Test::UploadedFile.new(StringIO.new(Random.bytes(2000)), "image/jpeg", original_filename: "Holiday.jpg")

    post "/api/v1/assets", params: { asset: { name: "Holiday", file: fake } }, headers: auth(user)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to include(Dam::FileContents::MESSAGE)
    expect(Dam::Asset.count).to eq(0)
  end
end
