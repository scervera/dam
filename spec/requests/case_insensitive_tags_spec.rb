require "rails_helper"

RSpec.describe "Tag names ignore case" do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant, role: "admin") }
  let!(:beach) { Dam::Tag.create!(name: "Beach", tenant: tenant) }

  it "adds the existing tag to an asset whatever the case sent" do
    asset = create_asset(user)

    post "/api/v1/assets/#{asset.id}/add_tag", params: { tag_name: "beach" }, headers: auth(user)

    expect(response).to have_http_status(:ok)
    expect(asset.reload.tags).to eq([ beach ])
    expect(Dam::Tag.where(tenant: tenant).count).to eq(1)
  end

  it "keeps the spelling of a new tag added to an asset" do
    asset = create_asset(user)

    post "/api/v1/assets/#{asset.id}/add_tag", params: { tag_name: "Summer Trip" }, headers: auth(user)

    expect(response).to have_http_status(:ok)
    expect(asset.reload.tag_names).to eq([ "Summer Trip" ])
  end

  it "rejects an invalid tag name" do
    asset = create_asset(user)

    post "/api/v1/assets/#{asset.id}/add_tag", params: { tag_name: "x" }, headers: auth(user)

    expect(response).to have_http_status(:unprocessable_content)
    expect(asset.reload.tags).to be_empty
  end

  it "returns the existing tag from POST /tags" do
    post "/api/v1/tags", params: { tag: { name: "BEACH" } }, headers: auth(user)

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.to_s).to include(beach.id.to_s)
    expect(Dam::Tag.where(tenant: tenant).count).to eq(1)
  end

  it "reuses existing tags for uploads and filters assets by tag in any case" do
    file = Rack::Test::UploadedFile.new(StringIO.new(DamSpecHelpers::PNG), "image/png", original_filename: "up.png")

    post "/api/v1/assets", params: { asset: { name: "up.png", file: file, tag_names: %w[beach BEACH Sunset] } }, headers: auth(user)

    expect(response).to have_http_status(:created)
    expect(Dam::Asset.last.tag_names).to contain_exactly("Beach", "Sunset")

    get "/api/v1/assets", params: { tag: "BEACH" }, headers: auth(user)
    expect(response.parsed_body["data"].map { _1["id"] }).to eq([ Dam::Asset.last.id.to_s ])

    get "/api/v1/tags/beach", headers: auth(user)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["assets"].map { |a| a["id"].to_s }).to eq([ Dam::Asset.last.id.to_s ])
  end

  it "lists assets in a smart folder whose tags differ in case" do
    asset = create_asset(user)
    asset.add_tag("beach")
    folder = Dam::SmartFolder.create!(name: "Sea", tag_criteria: "BEACH", user: user, tenant: tenant,
                                      visibility_level: "global", match_logic: "any", sort_order: 0)

    get "/api/v1/smart_folders/#{folder.id}/assets", headers: auth(user)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["data"].map { _1["id"].to_s }).to eq([ asset.id.to_s ])
  end
end
