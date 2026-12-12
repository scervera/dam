require "rails_helper"

RSpec.describe Dam::WatchedFolderSchedulerJob do
  it "enqueues its next run in :self_enqueue mode (the default)" do
    expect(Dam.config.watched_folder_scheduler).to eq(:self_enqueue)

    expect { described_class.perform_now }.to have_enqueued_job(described_class)
  end

  it "runs a single pass in :external mode" do
    allow(Dam.config).to receive(:watched_folder_scheduler).and_return(:external)

    expect { described_class.perform_now }.not_to have_enqueued_job(described_class)
  end

  it "starts scans of due folders" do
    allow(Dam.config).to receive(:watched_folder_scheduler).and_return(:external)
    folder = Dam::WatchedFolder.create!(tenant: create_tenant, name: "Inbox", path: Dir.tmpdir, active: true,
                                        scan_frequency_value: 5, scan_frequency_unit: "minutes",
                                        max_file_size_bytes: 10.megabytes, next_scan_at: 1.minute.ago)

    expect { described_class.perform_now }.to have_enqueued_job(Dam::WatchedFolderScanJob).with(folder.id)
  end

  describe "scheduling the next scan" do
    before { allow(Dam.config).to receive(:watched_folder_scheduler).and_return(:external) }

    def folder_at(path, **attrs)
      Dam::WatchedFolder.create!(tenant: create_tenant, name: "Inbox", path: path, active: true,
                                 scan_frequency_value: 5, scan_frequency_unit: "minutes",
                                 max_file_size_bytes: 10.megabytes, **attrs)
    end

    it "is a full interval after the scan starts, even when the last success was long ago" do
      folder = folder_at(Dir.tmpdir, last_scanned_at: 2.weeks.ago)
      folder.update_column(:next_scan_at, 1.minute.ago)

      described_class.perform_now

      expect(folder.reload.next_scan_at).to be_within(5.seconds).of(5.minutes.from_now)
    end

    it "doesn't rescan an unreadable folder on every pass" do
      folder = folder_at(Dir.tmpdir)
      folder.update_columns(path: "/nonexistent/dam-spec-folder", next_scan_at: 1.minute.ago)

      expect { described_class.perform_now }.to have_enqueued_job(Dam::WatchedFolderScanJob).with(folder.id)
      Dam::WatchedFolderScanJob.perform_now(folder.id)
      expect(folder.folder_scans.last).to be_failed

      expect { described_class.perform_now }.not_to have_enqueued_job(Dam::WatchedFolderScanJob)
      expect(folder.reload.next_scan_at).to be > 4.minutes.from_now
    end
  end

  describe "Dam::WatchedFolder#scan_now!" do
    it "starts one scan and doesn't leave the folder due for another" do
      allow(Dam.config).to receive(:watched_folder_scheduler).and_return(:external)
      folder = Dam::WatchedFolder.create!(tenant: create_tenant, name: "Inbox", path: Dir.tmpdir, active: true,
                                          scan_frequency_value: 2, scan_frequency_unit: "hours",
                                          max_file_size_bytes: 10.megabytes)

      expect { folder.scan_now! }.to have_enqueued_job(Dam::WatchedFolderScanJob).with(folder.id).exactly(:once)
      expect(folder.reload.next_scan_at).to be_within(5.seconds).of(2.hours.from_now)
      expect { described_class.perform_now }.not_to have_enqueued_job(Dam::WatchedFolderScanJob)
    end
  end
end
