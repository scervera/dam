require "rails_helper"

# Office, text, ePub, Pages, Numbers and Keynote files.
RSpec.describe "Documents" do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }

  def asset(filename, bytes)
    Dam.current_tenant = tenant
    Dam::Asset.new(name: filename, tenant: tenant, user: user).tap do |asset|
      asset.file.attach(io: StringIO.new(bytes), filename: filename, content_type: "application/octet-stream")
    end
  end

  def preview_size(record) = Vips::Image.new_from_buffer(record.preview.download, "").then { |image| [ image.width, image.height ] }

  ooxml = "application/vnd.openxmlformats-officedocument."
  {
    "Letter.doc" => [ :ole, "application/msword" ], "Sums.xls" => [ :ole, "application/vnd.ms-excel" ],
    "Talk.ppt" => [ :ole, "application/vnd.ms-powerpoint" ],
    "Secret.docx" => [ :ole, "#{ooxml}wordprocessingml.document" ], "Secret.xlsx" => [ :ole, "#{ooxml}spreadsheetml.sheet" ],
    "Secret.pptx" => [ :ole, "#{ooxml}presentationml.presentation" ]
  }.each do |name, (contents, type)|
    it "takes #{name} without looking inside, and leaves it without a preview" do
      record = asset(name, DesignFiles.public_send(contents)).tap(&:save!)
      record.generate_thumbnail

      expect(record).to have_attributes(content_type: type, file_type: "document")
      expect(record.thumbnail).not_to be_attached
      expect(Dam::AssetUrls.thumbnail_url(record)).to be_nil
    end
  end

  {
    "Letter.docx" => [ :office, "#{ooxml}wordprocessingml.document" ], "Letter.dotx" => [ :office, "#{ooxml}wordprocessingml.template" ],
    "Sums.xlsx" => [ :office, "#{ooxml}spreadsheetml.sheet" ], "Sums.xltx" => [ :office, "#{ooxml}spreadsheetml.template" ],
    "Talk.pptx" => [ :office, "#{ooxml}presentationml.presentation" ], "Talk.potx" => [ :office, "#{ooxml}presentationml.template" ],
    "Talk.ppsx" => [ :office, "#{ooxml}presentationml.slideshow" ],
    "Letter.pages" => [ :iwork, "application/vnd.apple.pages" ], "Sums.numbers" => [ :iwork, "application/vnd.apple.numbers" ],
    "Talk.key" => [ :iwork, "application/vnd.apple.keynote" ], "Old.pages" => [ :iwork09, "application/vnd.apple.pages" ],
    "Book.epub" => [ :epub, "application/epub+zip" ]
  }.each do |name, (contents, type)|
    it "takes #{name} and shows the picture inside" do
      record = asset(name, DesignFiles.public_send(contents)).tap(&:save!)
      record.generate_thumbnail

      expect(record).to have_attributes(content_type: type, file_type: "document", image_width: nil)
      expect(record.thumbnail).to be_attached
      expect(preview_size(record)).to eq([ 30, 20 ])
    end
  end

  it "takes an Office file without a picture, and plain text" do
    record = asset("Letter.docx", DesignFiles.office(picture: false)).tap(&:save!)
    record.generate_thumbnail
    expect(record.thumbnail).not_to be_attached

    expect(asset("Notes.txt", "Caf\u00e9").tap(&:save!)).to have_attributes(content_type: "text/plain", requires_thumbnail?: false)
  end

  it "finds the cover of an ePub 2 book, and one that is only called cover" do
    [ { metadata: '<meta name="cover" content="img1"/>', item: 'id="img1"' }, { item: 'id="Cover"' } ].each do |options|
      record = asset("Book.epub", DesignFiles.epub(**options)).tap(&:save!)
      record.generate_thumbnail
      expect(preview_size(record)).to eq([ 30, 20 ])
    end

    plain = asset("Book.epub", DesignFiles.epub(item: 'id="img1"')).tap(&:save!)
    plain.generate_thumbnail
    expect(plain.thumbnail).not_to be_attached
  end

  it "refuses private keys called .key, zip archives and files with macros" do
    expect(asset("server.key", "0123456789abcdef")).not_to be_valid
    expect(asset("server.key", "-----BEGIN PRIVATE KEY-----\nMII")).not_to be_valid
    expect(asset("Files.zip", DesignFiles.office)).not_to be_valid
    expect(asset("Sums.xlsm", DesignFiles.office)).not_to be_valid
  end

  it "lists them as documents" do
    types = Dam::Asset::DOCUMENT_CONTENT_TYPES
    expect(types).to include("application/epub+zip", "application/vnd.apple.pages", "text/plain", "application/msword")
    expect(types).to eq(types.uniq)
  end
end
