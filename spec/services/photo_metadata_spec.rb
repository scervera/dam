require "rails_helper"
require "rake"

# gps.heic is a generated black square with made-up EXIF data:
# 33.512345 S, 70.254321 W, 12.345 m below sea level.
RSpec.describe "Photo metadata" do
  let(:user) { create_user(create_tenant) }
  let(:fixture) { File.expand_path("../fixtures/files/gps.heic", __dir__) }
  let(:dir) { Dir.mktmpdir }

  after { FileUtils.remove_entry(dir) }

  # A copy of the fixture, with tags rewritten by ExifTool.
  def heic(*args)
    path = File.join(dir, "#{SecureRandom.hex(4)}.heic")
    FileUtils.cp(fixture, path)
    exiftool(path, *args) if args.any?
    path
  end

  def jpeg(*args)
    path = File.join(dir, "#{SecureRandom.hex(4)}.jpg")
    Vips::Image.black(16, 16, bands: 3).write_to_file(path)
    exiftool(path, *args) if args.any?
    path
  end

  def jpeg_with_tags_of(source) = jpeg("-tagsFromFile", source, "-exif:all")

  def exiftool(path, *args)
    system("exiftool", "-q", "-overwrite_original", *args, path, exception: true)
  end

  def upload(path, type = "image/heic")
    Dam.current_tenant = user.tenant
    asset = Dam::Asset.new(name: "photo", tenant: user.tenant, user: user)
    asset.file.attach(io: File.open(path), filename: File.basename(path), content_type: type)
    asset.save!
    asset.reload
  end

  def offsets = [ "-OffsetTimeOriginal=+01:00", "-OffsetTimeDigitized=+05:45" ]
  def dates(asset) = asset.exif_data.values_at("date_taken", "date_digitized")
  def gps(asset) = asset.exif_data.to_h.slice("gps_latitude", "gps_longitude", "gps_altitude")

  describe "the position of an uploaded photo" do
    it "is read from a real file as signed decimals" do
      position = gps(upload(fixture))

      expect(position["gps_latitude"]).to be_within(1e-6).of(-33.512345)
      expect(position["gps_longitude"]).to be_within(1e-6).of(-70.254321)
      expect(position["gps_altitude"]).to be_within(1e-6).of(-12.345)
    end

    { %w[N E] => [ 1, 1 ], %w[N W] => [ 1, -1 ], %w[S E] => [ -1, 1 ], %w[S W] => [ -1, -1 ] }.each do |refs, signs|
      it "is the same as for a JPEG with the same tags (#{refs.join('/')})" do
        path = heic("-GPSLatitudeRef=#{refs[0]}", "-GPSLongitudeRef=#{refs[1]}", "-GPSAltitudeRef#=0")
        position = gps(upload(path))
        jpeg = gps(upload(jpeg_with_tags_of(path), "image/jpeg"))

        expect(position.values.map(&:round)).to eq([ 34 * signs[0], 70 * signs[1], 12 ])
        expect(position.keys).to eq(jpeg.keys)
        position.each { |key, value| expect(value).to be_within(1e-9).of(jpeg[key]) }
      end
    end

    it "is left out when the photo has none, or only half of one" do
      expect(gps(upload(heic("-gps:all=")))).to be_empty
      expect(gps(upload(heic("-GPSLongitude=", "-GPSLongitudeRef=")))).to be_empty
    end

    it "leaves the other EXIF fields as they were" do
      expect(upload(fixture).exif_data.except("gps_latitude", "gps_longitude", "gps_altitude",
                                              "date_taken", "date_digitized")).to eq(
        "camera_make" => "TestMake", "camera_model" => "TestModel", "lens_model" => "TestLens",
        "aperture" => 1.8, "shutter_speed" => "1/120", "iso" => 100, "focal_length" => 26.0,
        "flash" => "Off, Did not fire", "white_balance" => "Auto", "metering_mode" => "Multi-segment",
        "exposure_mode" => "Auto", "x_resolution" => 25.4, "y_resolution" => 25.4, "resolution_unit" => 0
      )
    end
  end

  describe "the dates of an uploaded photo" do
    it "keep the photo's own time zone, as for a JPEG" do
      path = heic(*offsets, "-SubSecTimeOriginal=123")

      expect(dates(upload(path))).to eq([ "2026-01-02 03:04:05 +0100", "2026-01-02 03:04:05 +0545" ])
      expect(upload(jpeg_with_tags_of(path), "image/jpeg").exif_data["date_digitized"]).to eq("2026-01-02 03:04:05 +0545")
    end

    it "are right for an hour that the server's zone skips (daylight saving)" do
      zone = ENV["TZ"]
      ENV["TZ"] = "America/New_York"
      path = heic(*offsets, "-DateTimeOriginal=2026:03:08 02:30:00")

      expect(dates(upload(path)).first).to eq("2026-03-08 02:30:00 +0100")
    ensure
      ENV["TZ"] = zone
    end

    it "use the server's zone when the photo has none, or an invalid one" do
      server = Time.local(2026, 1, 2, 3, 4, 5).to_s

      expect(dates(upload(fixture))).to eq([ server, server ])
      expect(dates(upload(heic("-OffsetTimeOriginal#=   :  ", "-OffsetTimeDigitized#=nonsense")))).to eq([ server, server ])
    end
  end

  describe "the date taken of an uploaded JPEG" do
    def taken(*args) = upload(jpeg(*args), "image/jpeg").exif_data["date_taken"]
    def server(*args) = Time.local(*args).to_s

    modified = "-ModifyDate=2026:06:01 12:00:00"

    it "is when it was taken, not when the file was changed" do
      expect(taken("-DateTimeOriginal=2026:01:02 10:26:00", *offsets, modified)).to eq("2026-01-02 10:26:00 +0100")
      expect(taken("-DateTimeOriginal=2026:01:02 10:26:00", modified)).to eq(server(2026, 1, 2, 10, 26))
    end

    it "falls back to the date digitized, then to the date changed" do
      expect(taken("-CreateDate=2026:01:03 10:26:00", modified)).to eq(server(2026, 1, 3, 10, 26))
      expect(taken(modified)).to eq(server(2026, 6, 1, 12))
      expect(taken("-DateTimeOriginal#=    :  :     :  :  ", modified)).to eq(server(2026, 6, 1, 12))
    end

    it "survives an invalid time zone, with the other EXIF fields" do
      path = jpeg("-Make=TestMake", "-DateTimeOriginal=2026:01:02 10:26:00", "-OffsetTimeOriginal#=   :  ")

      expect(upload(path, "image/jpeg").exif_data).to include(
        "camera_make" => "TestMake", "date_taken" => server(2026, 1, 2, 10, 26)
      )
    end
  end

  describe Dam::GpsReader do
    def from(latitude, longitude, altitude = nil)
      described_class.from_tags(Struct.new(:gps_latitude, :gps_longitude, :gps_altitude).new(latitude, longitude, altitude))
    end

    it "accepts numbers, including zero" do
      expect(from(26.056197, -80.211114, 3)).to eq(gps_latitude: 26.056197, gps_longitude: -80.211114, gps_altitude: 3.0)
      expect(from(0, 0)).to eq(gps_latitude: 0.0, gps_longitude: 0.0)
    end

    it "gives nothing when either coordinate is unusable" do
      [ nil, "", "undef", "inf", Float::NAN, "26 deg 3' 22.31\" N", 200 ].each do |bad|
        expect(from(bad, 10)).to eq({})
        expect(from(10, bad)).to eq({})
      end
    end

    it "keeps the coordinates when only the altitude is unusable" do
      expect(from(1, 2, "undef")).to eq(gps_latitude: 1.0, gps_longitude: 2.0)
    end
  end

  describe Dam::ExifRepair do
    let(:log) { StringIO.new }

    # What 0.10.0 stored.
    def break_gps(asset)
      wrong = { "gps_latitude" => 33.0, "gps_longitude" => 70.0, "gps_altitude" => 12.3 }
      asset.update_columns(exif_data: asset.exif_data.merge(wrong).to_json, updated_at: 1.day.ago)
      asset
    end

    def repair(**options) = described_class.new(output: log, **options).call.to_h

    def announced
      ids = []
      ActiveSupport::Notifications.subscribed(->(event) { ids << event.payload[:asset].id }, "asset_updated.dam") { yield }
      ids
    end

    it "corrects only the GPS keys, announces the asset and does nothing the second time" do
      asset = upload(fixture)
      right = asset.exif_data
      break_gps(asset)

      expect(announced { expect(repair).to include(repaired: 1, failed: 0) }).to eq([ asset.id ])
      expect(asset.reload.exif_data).to eq(right)
      expect(asset.updated_at).to be > 1.minute.ago

      expect(announced { expect(repair).to eq(repaired: 0, unchanged: 1, failed: 0) }).to be_empty
    end

    it "saves nothing in a dry run" do
      asset = break_gps(upload(fixture))

      expect(announced { expect(repair(dry_run: true)).to include(repaired: 1) }).to be_empty
      expect(asset.reload.exif_data["gps_latitude"]).to eq(33.0)
      expect(log.string).to include("Asset #{asset.id}: gps_latitude 33.0 -> -33.5123")
    end

    it "removes a wrong position when the original has no usable one" do
      asset = break_gps(upload(heic("-GPSLongitude=", "-GPSLongitudeRef=")))

      expect(repair).to include(repaired: 1)
      expect(gps(asset.reload)).to be_empty
      expect(asset.exif_data["camera_make"]).to eq("TestMake")
    end

    it "carries on past missing and damaged originals, leaving those assets alone" do
      missing = break_gps(upload(heic))
      missing.file.service.delete(missing.file.key)
      damaged = break_gps(upload(heic("-Artist=Someone")))
      File.binwrite(damaged.file.service.path_for(damaged.file.key), "damaged")
      good = break_gps(upload(fixture))

      expect(repair).to eq(repaired: 1, unchanged: 0, failed: 2)
      expect([ missing, damaged ].map { |asset| asset.reload.exif_data["gps_latitude"] }).to eq([ 33.0, 33.0 ])
      expect(good.reload.exif_data["gps_latitude"]).to be < -33.5
      expect(log.string).to include("Asset #{missing.id}: skipped", "Asset #{damaged.id}: skipped")
    end

    it "corrects dates when the original has a time zone, and leaves them alone when not" do
      zoned = upload(heic(*offsets))
      unzoned = upload(fixture)
      [ zoned, unzoned ].each do |asset|
        dates = { "date_taken" => "2026-01-02 03:04:05 -0930", "date_digitized" => "2026-01-02 03:04:05 -0930" }
        asset.update_columns(exif_data: asset.exif_data.merge(dates).to_json)
      end

      expect(repair).to eq(repaired: 1, unchanged: 1, failed: 0)
      expect(dates(zoned.reload)).to eq([ "2026-01-02 03:04:05 +0100", "2026-01-02 03:04:05 +0545" ])
      expect(dates(unzoned.reload)).to eq([ "2026-01-02 03:04:05 -0930" ] * 2)
      expect(repair).to eq(repaired: 0, unchanged: 2, failed: 0)
    end

    it "corrects the date taken of an edited JPEG, and nothing else in it" do
      asset = upload(jpeg("-DateTimeOriginal=2026:01:02 10:26:00", *offsets, "-ModifyDate=2026:06:01 12:00:00"), "image/jpeg")
      right = asset.exif_data
      wrong = { "date_taken" => "2026-06-01 12:00:00 -0400", "gps_latitude" => 1.5 }
      asset.update_columns(exif_data: right.merge(wrong).to_json)

      expect(announced { expect(repair).to eq(repaired: 1, unchanged: 0, failed: 0) }).to eq([ asset.id ])
      expect(asset.reload.exif_data).to eq(right.merge("gps_latitude" => 1.5))
      expect(repair).to eq(repaired: 0, unchanged: 1, failed: 0)
    end

    it "keeps the stored zone of a JPEG whose time is right and whose original has no zone" do
      asset = upload(jpeg("-DateTimeOriginal=2026:01:02 10:26:00"), "image/jpeg")
      asset.update_columns(exif_data: asset.exif_data.merge("date_taken" => "2026-01-02 10:26:00 -0930").to_json)

      expect(repair).to eq(repaired: 0, unchanged: 1, failed: 0)
    end

    it "adds the zone of a JPEG whose time is right" do
      asset = upload(jpeg("-DateTimeOriginal=2026:01:02 10:26:00", *offsets), "image/jpeg")
      asset.update_columns(exif_data: asset.exif_data.merge("date_taken" => "2026-01-02 10:26:00 -0930").to_json)

      expect(repair).to include(repaired: 1)
      expect(dates(asset.reload).first).to eq("2026-01-02 10:26:00 +0100")
    end

    it "leaves photos without EXIF dates or positions, and other files, alone" do
      upload(jpeg, "image/jpeg")
      upload(heic("-gps:all=", "-time:all="))
      create_asset(user)

      expect(repair).to eq(repaired: 0, unchanged: 2, failed: 0)
    end

    it "runs as a rake task" do
      Rails.application.load_tasks unless Rake::Task.task_defined?("dam:exif:repair")
      task = Rake::Task["dam:exif:repair"]
      asset = break_gps(upload(fixture))

      ENV["DRY_RUN"] = "1"
      expect { task.execute }.to output(/Dry run, nothing saved\. Checked 1 .* 1 repaired/).to_stdout
      expect(asset.reload.exif_data["gps_latitude"]).to eq(33.0)

      ENV["DRY_RUN"] = "0"
      expect { task.execute }.to output(/Checked 1 .* 1 repaired/).to_stdout
      expect(asset.reload.exif_data["gps_latitude"]).to be < -33.5
    ensure
      ENV.delete("DRY_RUN")
    end
  end
end
