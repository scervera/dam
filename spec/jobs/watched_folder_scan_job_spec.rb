require "rails_helper"

RSpec.describe Dam::WatchedFolderScanJob do
  it "imports files and attributes them to Dam.config.import_user_for" do
    tenant = create_tenant
    importer = create_user(tenant, role: "owner")
    create_user(tenant)
    allow(Dam.config).to receive(:import_user_for).and_return(->(t) { t.users.find_by(role: "owner") })

    Dir.mktmpdir do |dir|
      File.binwrite(File.join(dir, "scan.png"), DamSpecHelpers::PNG)
      folder = Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: dir, active: true,
                                          scan_frequency_value: 5, scan_frequency_unit: "minutes",
                                          max_file_size_bytes: 10.megabytes)

      described_class.perform_now(folder.id)

      asset = Dam::Asset.find_by!(name: "scan.png")
      expect(asset.user).to eq(importer)
      expect(asset.tenant).to eq(tenant)
      expect(asset).to be_auto_imported
      expect(File.exist?(File.join(dir, "scan.png"))).to be(false) # moved into storage
    end
  end

  describe "file handling" do
    let(:tenant) { create_tenant }
    let!(:owner) { create_user(tenant, role: "owner") }

    def scan(dir)
      folder = Dam::WatchedFolder.find_or_create_by!(tenant: tenant, path: dir) do |f|
        f.assign_attributes(name: "Inbox", active: true, scan_frequency_value: 5, scan_frequency_unit: "minutes",
                            max_file_size_bytes: 10.megabytes)
      end
      described_class.perform_now(folder.id)
      folder.folder_scans.order(:id).last
    end

    it "never runs file names as shell commands" do
      Dir.mktmpdir do |dir|
        # A shell would create the marker in the current directory.
        marker = File.join(Dir.pwd, "dam_injection_marker")
        File.binwrite(File.join(dir, "x\"$(touch dam_injection_marker)\".png"), DamSpecHelpers::PNG)

        scan(dir)

        expect(File.exist?(marker)).to be(false)
        expect(Dam::Asset.unscoped.where(tenant: tenant).count).to eq(1)
      ensure
        FileUtils.rm_f(marker) if marker
      end
    end

    it "skips unsupported files and subfolders, counting them as skipped" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "notes.xyz"), "plain text")
        Dir.mkdir(File.join(dir, "sub"))
        File.binwrite(File.join(dir, "photo.png"), DamSpecHelpers::PNG)

        result = scan(dir)

        expect(result).to have_attributes(files_found: 2, files_processed: 1, files_skipped: 1)
        expect(File.exist?(File.join(dir, "notes.xyz"))).to be(true)
      end
    end

    it "skips a private key called .key, which isn't a Keynote document" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "server.key"), "0123456789abcdef")
        File.binwrite(File.join(dir, "Talk.key"), DesignFiles.iwork)

        expect(scan(dir)).to have_attributes(files_processed: 1, files_skipped: 1, errors_count: 0)
        expect(Dam::Asset.unscoped.where(tenant: tenant).pluck(:name)).to eq([ "Talk.key" ])
      end
    end

    it "leaves the preview of a PDF to the low-priority job" do
      Dir.mktmpdir do |dir|
        File.binwrite(File.join(dir, "Flyer.pdf"), DesignFiles.pdf)
        scan(dir)

        expect(Dam::PdfPreviewJob).to have_been_enqueued.once
        expect(Dam::AssetThumbnailJob).not_to have_been_enqueued
      end
    end

    context "with watched_folder_keep_originals" do
      before { allow(Dam.config).to receive(:watched_folder_keep_originals).and_return(true) }

      it "leaves originals in place and imports each file once" do
        Dir.mktmpdir do |dir|
          path = File.join(dir, "keep.png")
          File.binwrite(path, DamSpecHelpers::PNG)

          first = scan(dir)
          second = scan(dir)

          expect(File.exist?(path)).to be(true)
          expect(Dam::Asset.unscoped.where(tenant: tenant, original_path: path).count).to eq(1)
          expect(first).to have_attributes(files_processed: 1, files_skipped: 0)
          expect(second).to have_attributes(files_processed: 0, files_skipped: 1)
          expect(Dam::WatchFolderNotification.where(type: "scan_completed").count).to eq(1)
        end
      end

      it "works with a read-only folder" do
        Dir.mktmpdir do |dir|
          File.binwrite(File.join(dir, "ro.png"), DamSpecHelpers::PNG)
          File.chmod(0o555, dir)

          expect(scan(dir)).to have_attributes(status: "completed", files_processed: 1, errors_count: 0)
        ensure
          File.chmod(0o755, dir)
        end
      end
    end
  end

  describe "files that are left alone" do
    let(:tenant) { create_tenant }
    let!(:owner) { create_user(tenant, role: "owner") }

    def scan(dir)
      folder = Dam::WatchedFolder.find_or_create_by!(tenant: tenant, path: dir) do |f|
        f.assign_attributes(name: "Inbox", active: true, scan_frequency_value: 5, scan_frequency_unit: "minutes",
                            max_file_size_bytes: 10.megabytes)
      end
      described_class.perform_now(folder.id)
      folder.folder_scans.order(:id).last
    end

    it "never imports system clutter or hidden files" do
      Dir.mktmpdir do |dir|
        %w[.DS_Store ._photo.png Thumbs.db desktop.ini ~$report.png .hidden.png .dcubby-upload-1].each do |name|
          File.binwrite(File.join(dir, name), DamSpecHelpers::PNG)
        end
        File.binwrite(File.join(dir, "photo.png"), DamSpecHelpers::PNG)

        expect(scan(dir)).to have_attributes(files_found: 1, files_processed: 1)
        expect(Dam::Asset.unscoped.where(tenant: tenant).pluck(:name)).to eq([ "photo.png" ])
        expect(File.exist?(File.join(dir, ".DS_Store"))).to be(true)
      end
    end

    it "waits until a file has stopped changing" do
      allow(Dam.config).to receive(:watched_file_settle_seconds).and_return(10)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "copying.png")
        File.binwrite(path, DamSpecHelpers::PNG)

        expect(scan(dir)).to have_attributes(files_found: 0)
        expect(File.exist?(path)).to be(true)

        File.utime(Time.now - 11, Time.now - 11, path)
        expect(scan(dir)).to have_attributes(files_found: 1, files_processed: 1)
      end
    end
  end

  describe "network drops" do
    let(:tenant) { create_tenant }
    let!(:owner) { create_user(tenant, role: "owner") }
    let(:uploader) { create_user(tenant) }
    let(:drop_root) { Dir.mktmpdir }
    let(:watched_dir) { Dir.mktmpdir }
    let(:folder) do
      Dam::WatchedFolder.create!(tenant: tenant, name: "Inbox", path: watched_dir, active: true, network_drops: true,
                                 scan_frequency_value: 5, scan_frequency_unit: "minutes", max_file_size_bytes: 1.megabyte)
    end

    before do
      allow(Dam.config).to receive(:drop_root).and_return(drop_root)
      allow(Dam.config).to receive(:import_user_for).and_return(->(t) { t.users.find_by(role: "owner") })
      # Dropped files go even when the folder's own originals are kept.
      allow(Dam.config).to receive(:watched_folder_keep_originals).and_return(true)
    end

    after { FileUtils.rm_rf([ drop_root, watched_dir ]) }

    # Each file has its own contents: a second copy of one isn't imported.
    def drop(user, relative, content = DamSpecHelpers::PNG + relative)
      path = File.join(folder.drop_dir_for(user), relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, content)
      path
    end

    def scan
      described_class.perform_now(folder.id)
      folder.folder_scans.order(:id).last
    end

    it "imports drops, in subfolders too, as the uploader and removes them" do
      top = drop(uploader, "top.png")
      nested = drop(uploader, "Shoot/Day 1/nested.png")

      expect(scan).to have_attributes(files_found: 2, files_processed: 2)

      assets = Dam::Asset.unscoped.where(tenant: tenant)
      expect(assets.pluck(:name)).to contain_exactly("top.png", "nested.png")
      expect(assets.map(&:user).uniq).to eq([ uploader ])
      expect(assets.pluck(:original_path).uniq).to eq([ nil ])
      expect([ File.exist?(top), File.exist?(nested) ]).to eq([ false, false ])
      notification = Dam::WatchFolderNotification.find_by!(type: "file_imported", file_path: top)
      expect(notification.metadata).to eq("dropped_by" => { "id" => uploader.id })
    end

    it "says what the library has a dropped duplicate as, and who dropped it" do
      existing = create_asset(owner, name: "IMG_0042.png")
      path = drop(uploader, "Client-final.png", DamSpecHelpers::PNG)

      expect(scan).to have_attributes(files_processed: 0, files_skipped: 1)

      expect(File.exist?(path)).to be(false)
      notification = Dam::WatchFolderNotification.find_by!(type: "duplicate_removed")
      expect(notification.message).to include("Client-final.png", "IMG_0042.png")
      expect(notification.metadata).to eq("asset_id" => existing.id, "asset_name" => "IMG_0042.png", "dropped_by" => { "id" => uploader.id })
    end

    it "imports the folder's own files as the import user, alongside drops" do
      File.binwrite(File.join(watched_dir, "own.png"), DamSpecHelpers::PNG)
      drop(uploader, "dropped.png")

      scan

      expect(Dam::Asset.unscoped.find_by!(name: "own.png").user).to eq(owner)
      expect(Dam::Asset.unscoped.find_by!(name: "dropped.png").user).to eq(uploader)
      expect(File.exist?(File.join(watched_dir, "own.png"))).to be(true) # kept: keep_originals
    end

    it "credits the import user when the uploader has been disabled" do
      drop(uploader, "late.png")
      uploader.update!(disabled_at: Time.current)
      allow(Dam.config).to receive(:find_tenant_user)
        .and_return(->(t, id) { t.users.where(disabled_at: nil).find(id) })

      scan

      expect(Dam::Asset.unscoped.find_by!(name: "late.png").user).to eq(owner)
    end

    it "skips clutter, empty files and files still arriving" do
      drop(uploader, "._photo.png")
      drop(uploader, ".DS_Store")
      drop(uploader, ".hidden/inside.png")
      drop(uploader, "locked.png", "")
      allow(Dam.config).to receive(:watched_file_settle_seconds).and_return(10)
      drop(uploader, "arriving.png")

      expect(scan).to have_attributes(files_found: 0)
      expect(Dam::Asset.unscoped.where(tenant: tenant).count).to eq(0)
    end

    it "removes oversized drops and puts unsupported ones in quarantine, with a notification" do
      big = drop(uploader, "big.png", DamSpecHelpers::PNG + ("0" * 2.megabytes))
      odd = drop(uploader, "notes.xyz", "plain text")

      expect(scan).to have_attributes(files_found: 2, files_processed: 0, files_skipped: 2)
      expect([ File.exist?(big), File.exist?(odd) ]).to eq([ false, false ])
      expect(Dam::WatchFolderNotification.where(watched_folder: folder).pluck(:type))
        .to include("size_limit_exceeded", "drop_quarantined")
      expect(File.exist?(File.join(folder.drop_dir_for(uploader), "⚠️ Not imported", "notes.xyz"))).to be(true)
    end

    it "still imports what was dropped before network drops were turned off" do
      drop(uploader, "pending.png")
      folder.update!(network_drops: false)

      expect(scan).to have_attributes(files_processed: 1)
    end

    it "ignores directories that aren't user ids" do
      FileUtils.mkdir_p(File.join(folder.drop_dir, "lost+found"))
      File.binwrite(File.join(folder.drop_dir, "lost+found", "x.png"), DamSpecHelpers::PNG)

      expect(scan).to have_attributes(files_found: 0)
    end

    it "cleans up old leftovers but keeps recent ones and the user's own directory" do
      old = 2.hours.ago.to_time
      junk = [ drop(uploader, "._a.png"), drop(uploader, "empty.png", ""), drop(uploader, ".Trashes/x.png") ]
      FileUtils.mkdir_p(File.join(folder.drop_dir_for(uploader), "Empty/Deeper"))
      recent = drop(uploader, "._recent.png")
      (junk + [ File.join(folder.drop_dir_for(uploader), "Empty/Deeper"), File.join(folder.drop_dir_for(uploader), "Empty"),
                File.join(folder.drop_dir_for(uploader), ".Trashes") ]).each { |p| File.utime(old, old, p) }

      scan

      user_dir = folder.drop_dir_for(uploader)
      expect(Dir.exist?(user_dir)).to be(true)
      expect(Dir.children(user_dir)).to eq([ "._recent.png" ])
      expect(File.exist?(recent)).to be(true)
    end
  end

  describe "when the folder can't be read" do
    it "notifies when it starts failing, not again while it stays broken" do
      tenant = create_tenant
      create_user(tenant, role: "owner")
      folder = Dam::WatchedFolder.create!(tenant: tenant, name: "USB", path: Dir.tmpdir, active: true,
                                          scan_frequency_value: 5, scan_frequency_unit: "minutes",
                                          max_file_size_bytes: 10.megabytes)
      folder.update_column(:path, "/nonexistent/dam-spec-usb")
      failures = -> { Dam::WatchFolderNotification.where(watched_folder: folder, type: "scan_failed").count }

      3.times { described_class.perform_now(folder.id) }

      expect(folder.folder_scans.failed.count).to eq(3)
      expect(failures.call).to eq(1)
    end

    it "notifies again after it has recovered and then fails" do
      tenant = create_tenant
      create_user(tenant, role: "owner")
      Dir.mktmpdir do |dir|
        folder = Dam::WatchedFolder.create!(tenant: tenant, name: "NAS", path: dir, active: true,
                                            scan_frequency_value: 5, scan_frequency_unit: "minutes",
                                            max_file_size_bytes: 10.megabytes)
        failures = -> { Dam::WatchFolderNotification.where(watched_folder: folder, type: "scan_failed").count }

        folder.update_column(:path, "/nonexistent/dam-spec-nas")
        described_class.perform_now(folder.id)
        folder.update_column(:path, dir)
        described_class.perform_now(folder.id)
        folder.update_column(:path, "/nonexistent/dam-spec-nas")
        described_class.perform_now(folder.id)

        expect(failures.call).to eq(2)
      end
    end
  end
end
