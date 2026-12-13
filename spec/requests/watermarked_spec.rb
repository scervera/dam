require "rails_helper"

RSpec.describe "GET /assets/:id/watermarked" do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }
  let(:logo) { (Vips::Image.black(10, 10) + [ 255, 0, 0 ]).cast(:uchar).copy(interpretation: :srgb).write_to_buffer(".png") }
  let(:photo) { (Vips::Image.black(200, 100) + 255).cast(:uchar).copy(interpretation: :srgb).write_to_buffer(".jpg") }
  let!(:asset) do
    Dam.current_tenant = tenant
    Dam::Asset.new(name: "Beach Day.jpg", tenant: tenant, user: user).tap do |asset|
      asset.file.attach(io: StringIO.new(photo), filename: "beach.jpg", content_type: "image/jpeg")
      asset.save!
    end
  end
  let(:watermark) { { image: logo, opacity: 1, scale: 0.25, position: "bottom_right" } }

  before do
    seen = []
    allow(Dam.config).to receive(:watermark_for).and_return(->(t) { seen << t; watermark })
    @seen_tenants = seen
  end

  it "sends a watermarked copy of the image as an attachment, and stores nothing" do
    expect { get "/api/v1/assets/#{asset.id}/watermarked", headers: auth(user) }.not_to change(ActiveStorage::Blob, :count)

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/jpeg")
    expect(response.headers["Content-Disposition"]).to include("attachment", %(filename="Beach Day-watermarked.jpg"))
    expect(response.headers["Cache-Control"]).to include("no-store")
    image = Vips::Image.new_from_buffer(response.body, "")
    expect([ image.width, image.height ]).to eq([ 200, 100 ])
    expect(image.getpoint(185, 85)[1]).to be < 40
    expect(@seen_tenants).to eq([ tenant ])
    expect(asset.file.download.b).to eq(photo.b)
  end

  it "is 404 when the tenant has no watermark" do
    allow(Dam.config).to receive(:watermark_for).and_return(->(_) { nil })

    get "/api/v1/assets/#{asset.id}/watermarked", headers: auth(user)
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body["error"]).to match(/No watermark/)
  end

  it "is 422 for files that aren't images" do
    asset.file.blob.update!(content_type: "video/mp4", filename: "clip.mp4")

    get "/api/v1/assets/#{asset.id}/watermarked", headers: auth(user)
    expect(response).to have_http_status(422)
  end

  it "is 422 when the watermark can't be read" do
    watermark[:image] = "not an image"

    get "/api/v1/assets/#{asset.id}/watermarked", headers: auth(user)
    expect(response).to have_http_status(422)
    expect(response.parsed_body["error"]).to match(/watermark image could not be read/)
  end

  it "needs a signed-in user of the asset's tenant" do
    get "/api/v1/assets/#{asset.id}/watermarked"
    expect(response).to have_http_status(:unauthorized)

    get "/api/v1/assets/#{asset.id}/watermarked", headers: auth(create_user(create_tenant("Other")))
    expect(response).to have_http_status(:not_found)
  end
end
