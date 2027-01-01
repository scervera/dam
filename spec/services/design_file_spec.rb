require "rails_helper"

RSpec.describe Dam::DesignFile do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }

  def asset(filename, bytes, declared: nil)
    Dam.current_tenant = tenant
    Dam::Asset.new(name: filename, tenant: tenant, user: user).tap do |asset|
      asset.file.attach(io: StringIO.new(bytes), filename: filename, content_type: declared)
    end
  end

  def image(attachment) = Vips::Image.new_from_buffer(attachment.download, "")
  def size(attachment) = image(attachment).then { |picture| [ picture.width, picture.height ] }

  # name, contents, type, category, preview size
  [
    [ "Poster.psd", :psd, "image/vnd.adobe.photoshop", "image", [ 60, 40 ] ],
    [ "Logo.ai", :pdf, "application/illustrator", "document", [ 1920, 960 ] ],
    [ "Flyer.pdf", :pdf, "application/pdf", "pdf", [ 1920, 960 ] ],
    [ "Book.indd", :indd, "application/x-adobe-indesign", "document", [ 30, 20 ] ],
    [ "Template.indt", :indd, "application/x-adobe-indesign", "document", [ 30, 20 ] ],
    [ "Book.idml", :idml, "application/vnd.adobe.indesign-idml-package", "document", [ 30, 20 ] ],
    [ "Card.pxd", :pixelmator, "image/x-pixelmator", "image", [ 30, 20 ] ],
    [ "Card.pxm", :pixelmator, "image/x-pixelmator", "image", [ 30, 20 ] ]
  ].each do |name, contents, type, category, preview_size|
    it "takes #{name} and makes its thumbnail and preview" do
      record = asset(name, DesignFiles.public_send(contents), declared: "application/octet-stream")
      record.save!

      expect(record.content_type).to eq(type)
      expect(record.file_type).to eq(category)
      expect(record.requires_thumbnail?).to be(true)

      record.generate_thumbnail

      expect(size(record.preview)).to eq(preview_size)
      expect(image(record.thumbnail).width).to be <= 200
      red, green, = image(record.preview).getpoint(5, 5)
      expect(red).to be > 200
      expect(green).to be < 60
    end
  end

  it "draws pages on white, not on transparency" do
    record = asset("Logo.ai", DesignFiles.pdf).tap(&:save!)
    record.generate_thumbnail

    expect(record.preview.content_type).to eq("image/jpeg")
    expect(image(record.preview).getpoint(1900, 5)).to all(be > 250)
  end

  it "takes an EPS file without a picture inside, and leaves it without a thumbnail" do
    record = asset("Logo.eps", DesignFiles.eps).tap(&:save!)
    record.generate_thumbnail

    expect(record.content_type).to eq("application/postscript")
    expect(record.thumbnail).not_to be_attached
    expect(Dam::AssetUrls.thumbnail_url(record)).to be_nil
  end

  it "leaves a damaged Photoshop file without a thumbnail, and never offers the original as one" do
    record = asset("Poster.psd", DesignFiles.psd.byteslice(0, 20)).tap(&:save!)
    record.generate_thumbnail

    expect(record.thumbnail).not_to be_attached
    expect(Dam::AssetUrls.thumbnail_url(record)).to be_nil
    expect(Dam::AssetUrls.preview_url(record)).to be_nil
  end

  it "refuses other files with a Photoshop or Pixelmator name" do
    # .pxd is also the extension of Cython source files.
    [ [ "cython.pxd", "cdef extern from 'a.h':\n" ], [ "fake.psd", Random.bytes(2000) ] ].each do |name, bytes|
      record = asset(name, bytes)
      expect(record).not_to be_valid
      expect(record.errors.full_messages).to include(Dam::FileContents::MESSAGE)
    end
  end

  it "doesn't take the preview's size for a Pixelmator document's" do
    record = asset("Card.pxd", DesignFiles.pixelmator).tap(&:save!)
    record.generate_thumbnail

    expect(record.reload.image_width).to be_nil
  end

  it "ignores an embedded preview that is too large" do
    stub_const("Dam::DesignFile::MAX_EMBEDDED_BYTES", 10)
    record = asset("Card.pxd", DesignFiles.pixelmator).tap(&:save!)
    record.generate_thumbnail

    expect(record.thumbnail).not_to be_attached
  end

  describe "the drawing process" do
    let(:file) { Tempfile.new([ "page", ".pdf" ], binmode: true).tap { |f| f.write(DesignFiles.pdf); f.close } }

    it "doesn't get the app's environment" do
      ENV["DAM_SPEC_SECRET"] = "secret"
      expect(Process).to receive(:spawn).and_wrap_original do |spawn, env, *args, **options|
        expect(env.keys).not_to include("DAM_SPEC_SECRET")
        expect(options[:unsetenv_others]).to be(true)
        spawn.call(env, *args, **options)
      end
      expect(described_class.picture_of(file.path, "application/pdf")).to be_present
    ensure
      ENV.delete("DAM_SPEC_SECRET")
    end

    it "is stopped when it takes too long" do
      stub_const("Dam::DesignFile::RENDER_TIMEOUT", 0)
      allow(Process).to receive(:spawn).and_wrap_original { |spawn, *| spawn.call("sleep", "30") }

      expect(described_class.picture_of(file.path, "application/pdf")).to be_nil
    end

    it "leaves libvips's loaders for these formats blocked in the app" do
      described_class.picture_of(file.path, "application/pdf")
      expect { Vips::Image.new_from_file(file.path) }.to raise_error(Vips::Error)
    end
  end

  describe "AI tagging" do
    include ActiveJob::TestHelper

    before { allow(Dam).to receive(:ai_tagging_enabled?).and_return(true) }

    it "waits for a design file's preview" do
      record = asset("Poster.psd", DesignFiles.psd)
      expect { record.save! }.not_to have_enqueued_job(Dam::Ai::AutoTaggingJob)
      expect { Dam::ThumbnailGenerationJob.perform_now(record.id) }.to have_enqueued_job(Dam::Ai::AutoTaggingJob).with(record.id)
    end
  end

  describe "the API", type: :request do
    it "lists them under their categories" do
      asset("Poster.psd", DesignFiles.psd).save!
      asset("Card.pxd", DesignFiles.pixelmator).save!
      asset("Book.indd", DesignFiles.indd).save!

      names = lambda do |category|
        get "/api/v1/assets", params: { category: category }, headers: auth(user)
        response.parsed_body["data"].then { |data| data.is_a?(Hash) ? data["data"] : data }.map { |item| item.dig("attributes", "name") }
      end
      expect(names.call("image")).to contain_exactly("Poster.psd", "Card.pxd")
      expect(names.call("document")).to contain_exactly("Book.indd")
    end

    it "doesn't edit or watermark them" do
      record = asset("Poster.psd", DesignFiles.psd).tap(&:save!)

      get "/api/v1/assets/#{record.id}/watermarked", headers: auth(user)
      expect(response).to have_http_status(:unprocessable_content)
      post "/api/v1/assets/#{record.id}/derivatives", params: { derivative: { operations: {} } }, headers: auth(user)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to match(/Photoshop and Pixelmator/)
    end
  end
end
