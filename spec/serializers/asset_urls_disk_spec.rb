require "rails_helper"

RSpec.describe Dam::AssetUrls do
  describe ".disk?" do
    it "is true for files on this server's disk", :disk_storage do
      expect(described_class.disk?(ActiveStorage::Blob.service)).to be(true)
    end

    it "is false for files in an S3 bucket, where DiskService isn't loaded", :s3_storage do
      expect(defined?(ActiveStorage::Service::DiskService)).to be_nil
      expect(described_class.disk?(ActiveStorage::Blob.service)).to be(false)
      expect(described_class.presignable?(create_asset(create_user(create_tenant)).file.blob)).to be(true)
    end

    # Active Storage loads only the services storage.yml names: with S3, DiskService isn't defined.
    it "is false, without raising, when DiskService isn't loaded" do
      hide_const("ActiveStorage::Service::DiskService")
      expect(described_class.disk?(Object.new)).to be(false)
    end
  end

  describe ".presignable?" do
    it "presigns a blob in storage that isn't the disk, also when DiskService isn't loaded" do
      hide_const("ActiveStorage::Service::DiskService")
      expect(described_class.presignable?(instance_double(ActiveStorage::Blob, service: Object.new))).to be(true)
    end
  end
end
