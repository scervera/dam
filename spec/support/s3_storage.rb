# Runs the specs with files in a real S3-compatible bucket instead of on disk.
#
# Hosts with S3 storage (AWS S3, Cloudflare R2, Backblaze B2) take code paths that disk storage
# never reaches: 0.12.1 broke every upload on them while every spec passed. STORAGE_PROVIDER=s3
# makes the dummy app use an `s3` service (spec/dummy/config/storage.yml), so
# ActiveStorage::Service::DiskService is never loaded, just as on those hosts. CI runs it
# against Garage:
#
#   bin/test-garage rspec [ARGS]
#
# Tags: `disk_storage: true` examples need disk storage and are skipped here;
# `s3_storage: true` examples need a bucket and are skipped on disk.
module S3Storage
  module_function

  mattr_accessor :started_at

  def enabled? = ENV["STORAGE_PROVIDER"] == "s3"

  def service = ActiveStorage::Blob.service
  def client = service.client.client
  def bucket = service.bucket.name

  # The run deletes what it writes, so it must never be pointed at a real library.
  def check_bucket_name!
    return if bucket.to_s.match?(/test/i)

    abort "STORAGE_PROVIDER=s3 in specs needs a bucket used only for tests: its name must contain \"test\" " \
          "(S3_BUCKET is #{bucket.inspect})."
  end

  def create_bucket
    client.head_bucket(bucket: bucket)
  rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchBucket
    client.create_bucket(bucket: bucket)
  end

  # Removes the objects written since the run started, and unfinished multipart uploads.
  def clean(since)
    client.list_multipart_uploads(bucket: bucket).uploads.each do |upload|
      client.abort_multipart_upload(bucket: bucket, key: upload.key, upload_id: upload.upload_id) if upload.initiated >= since
    end
    service.bucket.objects.each { |object| object.delete if object.last_modified >= since }
  end

  def allow_bucket_connections
    WebMock.disable_net_connect!(allow: URI(client.config.endpoint.to_s).host)
  end
end

RSpec.configure do |config|
  if S3Storage.enabled?
    config.filter_run_excluding disk_storage: true

    config.before(:suite) do
      S3Storage.check_bucket_name!
      S3Storage.allow_bucket_connections
      S3Storage.create_bucket
      # A minute's leeway for a clock that differs from the bucket's.
      S3Storage.started_at = Time.now - 60
    end

    config.after(:suite) { S3Storage.clean(S3Storage.started_at) }
  else
    config.filter_run_excluding s3_storage: true
  end
end
