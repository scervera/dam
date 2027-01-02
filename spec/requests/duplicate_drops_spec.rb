require "rails_helper"

RSpec.describe "Network drops the library already had" do
  let(:tenant) { create_tenant }
  let(:owner) { create_user(tenant, role: "admin") }
  let(:uploader) { create_user(tenant) }
  let(:drop_root) { Dir.mktmpdir }
  let(:folder) do
    Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: Dir.mktmpdir, active: true, network_drops: true,
                               scan_frequency_value: 5, scan_frequency_unit: "minutes", max_file_size_bytes: 1.megabyte)
  end
  let!(:existing) { create_asset(owner, name: "IMG_0042.png") }

  before { allow(Dam.config).to receive_messages(drop_root: drop_root, import_user_for: ->(_t) { owner }) }
  after { FileUtils.rm_rf([ drop_root, folder.path ]) }

  def drop_and_scan(name, content = DamSpecHelpers::PNG)
    FileUtils.mkdir_p(folder.drop_dir_for(uploader))
    File.binwrite(File.join(folder.drop_dir_for(uploader), name), content)
    Dam::WatchedFolderScanJob.perform_now(folder.id)
  end

  def list(user)
    get "/api/v1/duplicate_drops", headers: auth(user)
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def names(user) = list(user)["items"].pluck("name")

  it "tells the person who dropped the file which asset has it, and nobody else" do
    drop_and_scan("Client-final.png")
    drop_and_scan("new.png", DamSpecHelpers::PNG + "new")

    expect(list(uploader)).to match("total" => 1, "items" => [
      a_hash_including("name" => "Client-final.png", "asset_id" => existing.id, "asset_name" => "IMG_0042.png", "dropped_at" => be_present)
    ])
    expect(list(owner)).to eq("items" => [], "total" => 0)
  end

  it "lists the same file dropped again once" do
    2.times { drop_and_scan("Client-final.png") }
    drop_and_scan("other-name.png")
    expect(names(uploader)).to eq(%w[other-name.png Client-final.png])
  end

  it "clears the ones named, of one's own only" do
    %w[a.png b.png].each { |name| drop_and_scan(name) }
    id = list(uploader)["items"].find { |item| item["name"] == "a.png" }["id"]

    delete "/api/v1/duplicate_drops", params: { ids: [ id ] }, headers: auth(owner)
    expect(names(uploader)).to contain_exactly("a.png", "b.png")
    delete "/api/v1/duplicate_drops", headers: auth(uploader)
    expect(names(uploader)).to contain_exactly("a.png", "b.png")

    delete "/api/v1/duplicate_drops", params: { ids: [ id ] }, headers: auth(uploader)
    expect(response).to have_http_status(:no_content)
    expect(names(uploader)).to eq([ "b.png" ])
    expect(Dam::Asset.exists?(existing.id)).to be(true)
  end

  it "leaves out assets in the recycle bin and old drops, and goes with the asset" do
    drop_and_scan("a.png")
    existing.update!(deleted_at: Time.current)
    expect(names(uploader)).to eq([])
    existing.update!(deleted_at: nil)
    expect(names(uploader)).to eq([ "a.png" ])

    Dam::DuplicateDrop.update_all(dropped_at: 31.days.ago)
    expect(names(uploader)).to eq([])
    drop_and_scan("b.png")
    expect(Dam::DuplicateDrop.pluck(:name)).to eq([ "b.png" ])

    existing.destroy!
    expect(Dam::DuplicateDrop.count).to eq(0)
  end
end
