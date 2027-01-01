require "rails_helper"

RSpec.describe "Network drops that can't be imported" do
  let(:tenant) { create_tenant }
  let(:admin) { create_user(tenant, role: "admin") }
  let(:uploader) { create_user(tenant) }
  let(:other) { create_user(tenant) }
  let(:drop_root) { Dir.mktmpdir }
  let(:folder) do
    Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: Dir.mktmpdir, active: true, network_drops: true,
                               scan_frequency_value: 5, scan_frequency_unit: "minutes", max_file_size_bytes: 1.megabyte)
  end

  before { allow(Dam.config).to receive_messages(drop_root: drop_root, import_user_for: ->(_t) { admin }) }
  after { FileUtils.rm_rf([ drop_root, folder.path ]) }

  def drop(user, relative, content = "x", at: nil)
    path = File.join(folder.drop_dir_for(user), relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, content)
    File.utime(at, at, path) if at
    path
  end

  # A Pages document that is a folder, with pictures inside.
  def drop_document(user, name = "Letter.pages")
    drop(user, "#{name}/Index.zip", "zip")
    drop(user, "#{name}/preview.jpg", DesignFiles.picture(".jpg"))
    drop(user, "#{name}/Data/empty.bin", "")
    drop(user, "#{name}/Data/photo.png", DamSpecHelpers::PNG)
  end

  def quarantine(user, name = nil) = File.join(*[ folder.drop_dir_for(user), "⚠️ Not imported", name ].compact)
  def tree(dir) = Dir.glob("**/*", base: dir).sort
  def scan = Dam::WatchedFolderScanJob.perform_now(folder.id)
  def notifications = Dam::WatchFolderNotification.where(type: "drop_quarantined")
  def items = response.parsed_body["items"]

  it "moves a document that is a folder there whole, once, and imports what is beside it" do
    drop_document(uploader, "Project/Letter.pages")
    drop(uploader, "Project/photo.png", DamSpecHelpers::PNG)

    2.times { scan }

    expect(Dam::Asset.unscoped.pluck(:name)).to eq([ "photo.png" ])
    expect(tree(quarantine(uploader))).to eq(%w[Letter.pages Letter.pages/Data Letter.pages/Data/empty.bin Letter.pages/Data/photo.png
                                                Letter.pages/Index.zip Letter.pages/preview.jpg])
    expect(notifications.sole.message).to include("Letter.pages", "saved as a folder")
    expect(notifications.sole.metadata["dropped_by"]).to eq("id" => uploader.id)
  end

  it "keeps everything in quarantine however old it gets, and removes the folder once it's empty" do
    drop_document(uploader)
    scan
    Find.find(quarantine(uploader)) { |path| File.utime(2.days.ago.to_time, 2.days.ago.to_time, path) }
    before = tree(quarantine(uploader))
    scan
    expect(tree(quarantine(uploader))).to eq(before)

    FileUtils.rm_rf(quarantine(uploader, "Letter.pages"))
    File.write(quarantine(uploader, ".DS_Store"), "x")
    scan
    expect(File.exist?(quarantine(uploader))).to be(false)
  end

  it "takes unsupported and damaged files, without replacing one of the same name" do
    drop(uploader, "data.xyz", "first")
    drop(uploader, "sub/data.xyz", "second")
    drop(uploader, "photo.jpg", "not a photo")
    2.times { scan }

    expect(tree(quarantine(uploader))).to eq([ "data 2.xyz", "data.xyz", "photo.jpg" ])
    expect(%w[data.xyz data\ 2.xyz].map { |name| File.read(quarantine(uploader, name)) }).to contain_exactly("first", "second")
    expect(notifications.count).to eq(3)
    expect(Dam::WatchFolderNotification.where(type: "file_import_failed")).to be_empty
  end

  it "waits until the whole document has arrived, and leaves old files of an arriving one alone" do
    allow(Dam.config).to receive(:watched_file_settle_seconds).and_return(10)
    drop(uploader, "Letter.pages/Data/empty.bin", "", at: 3.hours.ago.to_time)
    drop(uploader, "Letter.pages/Index.zip", "zip", at: 3.hours.ago.to_time)
    newest = drop(uploader, "Letter.pages/preview.jpg", "jpg", at: 30.seconds.ago.to_time)
    dirs = [ folder.drop_dir_for(uploader) + "/Letter.pages/Data", folder.drop_dir_for(uploader) + "/Letter.pages" ]
    dirs.each { |dir| File.utime(3.hours.ago.to_time, 3.hours.ago.to_time, dir) }

    scan
    expect(File.exist?(newest)).to be(true)
    expect(File.exist?(File.join(dirs.first, "empty.bin"))).to be(true)

    File.utime(61.seconds.ago.to_time, 61.seconds.ago.to_time, newest)
    scan
    expect(File.exist?(quarantine(uploader, "Letter.pages/preview.jpg"))).to be(true)
  end

  it "leaves a drop where it is when it can't be moved" do
    path = drop(uploader, "data.xyz")
    allow(File).to receive(:rename).and_raise(Errno::EACCES)
    scan

    expect(File.exist?(path)).to be(true)
    expect(notifications).to be_empty
  end

  describe "the API" do
    before do
      drop_document(uploader)
      drop(other, "data.xyz", "12345")
      scan
    end

    it "lists and counts everyone's in a folder for admins" do
      get "/api/v1/quarantined_drops", params: { watched_folder_id: folder.id }, headers: auth(admin)

      expect(items.map { |item| item.slice("name", "kind", "dropped_by") }).to eq([
        { "name" => "Letter.pages", "kind" => "folder", "dropped_by" => { "id" => uploader.id } },
        { "name" => "data.xyz", "kind" => "file", "dropped_by" => { "id" => other.id } }
      ])
      expect(items.last["size"]).to eq(5)

      get "/api/v1/watched_folders", headers: auth(admin)
      expect(response.parsed_body.sole["quarantined_count"]).to eq(2)
    end

    it "lists people their own only" do
      get "/api/v1/quarantined_drops", headers: auth(other)
      expect(items.map { |item| item["name"] }).to eq([ "data.xyz" ])
      expect(items.sole).not_to have_key("dropped_by")

      get "/api/v1/quarantined_drops", params: { watched_folder_id: folder.id }, headers: auth(other)
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/quarantined_drops", params: { watched_folder_id: folder.id }, headers: auth(create_user(create_tenant, role: "admin"))
      expect(response).to have_http_status(:not_found)
    end

    it "deletes one's own, and for admins anyone's" do
      get "/api/v1/quarantined_drops", headers: auth(uploader)
      id = items.sole["id"]

      delete "/api/v1/quarantined_drops/#{id}", headers: auth(other)
      expect(response).to have_http_status(:not_found)
      delete "/api/v1/quarantined_drops/#{id}", headers: auth(uploader)
      expect(response).to have_http_status(:no_content)
      expect(File.exist?(quarantine(uploader))).to be(false)
      expect(File.exist?(quarantine(other, "data.xyz"))).to be(true)

      get "/api/v1/quarantined_drops", params: { watched_folder_id: folder.id }, headers: auth(admin)
      delete "/api/v1/quarantined_drops/#{items.sole['id']}", params: { watched_folder_id: folder.id }, headers: auth(admin)
      expect(response).to have_http_status(:no_content)
      expect(File.exist?(quarantine(other))).to be(false)
    end
  end

  it "has nothing to list without network drops on the server" do
    folder
    allow(Dam.config).to receive(:drop_root).and_return(nil)
    get "/api/v1/quarantined_drops", headers: auth(uploader)
    expect(items).to eq([])
  end
end
