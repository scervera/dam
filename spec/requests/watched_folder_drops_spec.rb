require "rails_helper"

RSpec.describe "Watched folder network drops" do
  let(:tenant) { create_tenant }
  let(:admin) { create_user(tenant, role: "admin") }
  let(:drop_root) { Dir.mktmpdir }
  let(:folder) do
    Dam::WatchedFolder.create!(tenant: tenant, name: "Studio Inbox", path: Dir.tmpdir, scan_frequency_value: 5,
                               scan_frequency_unit: "minutes", max_file_size_bytes: 10.megabytes)
  end

  before do
    allow(Dam.config).to receive(:drop_root).and_return(drop_root)
    allow(Dam.config).to receive(:dav_url_for).and_return(->(f) { "https://dam.example/dav/#{f.dav_slug}/" })
  end

  after { FileUtils.rm_rf(drop_root) }

  it "turns drops on for a group and returns the settings and address" do
    group = Dam::Group.create!(tenant: tenant, owner: admin, name: "Photographers")

    patch "/api/v1/watched_folders/#{folder.id}", headers: auth(admin), as: :json,
          params: { watched_folder: { network_drops: true, drop_access: "groups", drop_group_ids: [ group.id ],
                                      dav_slug: "ignored" } }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(
      "network_drops" => true, "drop_access" => "groups", "drop_group_ids" => [ group.id ],
      "dav_slug" => "studio-inbox", "dav_url" => "https://dam.example/dav/studio-inbox/"
    )
  end

  it "has no address while drops are off" do
    get "/api/v1/watched_folders/#{folder.id}", headers: auth(admin)

    expect(response.parsed_body).to include("network_drops" => false, "drop_access" => "writers",
                                            "drop_group_ids" => [], "dav_url" => nil)
  end

  it "explains why drops can't be turned on" do
    allow(Dam.config).to receive(:network_drops_unavailable_reason).and_return(->(_t) { "Network drops need HTTPS." })

    patch "/api/v1/watched_folders/#{folder.id}", headers: auth(admin), as: :json,
          params: { watched_folder: { network_drops: true } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["errors"]).to eq([ "Network drops need HTTPS." ])
  end
end
