require "rails_helper"

RSpec.describe "Dam::Asset.accepted_file_types" do
  let(:list) { Dam::Asset.accepted_file_types }

  def entry(extension) = list.find { |type| type[:extensions].include?(extension) }

  it "gives each type's extensions, category and whether it can be edited" do
    expect(entry("psd")).to eq(content_type: "image/vnd.adobe.photoshop", extensions: %w[psb psd], file_type: "image", editable: false)
    expect(entry("pxm")).to eq(content_type: "image/x-pixelmator", extensions: %w[pxd pxm], file_type: "image", editable: false)
    expect(entry("jpg")).to include(content_type: "image/jpeg", file_type: "image", editable: true)
    expect(entry("mov")).to include(content_type: "video/quicktime", file_type: "video", editable: false)
    expect(entry("mp3")).to include(content_type: "audio/mpeg", file_type: "audio", editable: false)
    expect(entry("pdf")).to eq(content_type: "application/pdf", extensions: %w[pdf], file_type: "pdf", editable: false)
    expect(entry("ai")).to include(content_type: "application/illustrator", file_type: "document", editable: false)
    expect(entry("eps")).to include(content_type: "application/postscript", file_type: "document")
    expect(entry("idml")).to include(content_type: "application/vnd.adobe.indesign-idml-package", file_type: "document")
  end

  it "leaves out types without an extension, and extensions that aren't accepted" do
    expect(list.map { |type| type[:content_type] }).not_to include("audio/x-pn-windows-acm")
    expect(%w[zip docm exe svg].filter_map { |extension| entry(extension) }).to be_empty
  end

  it "lists each extension once, with the type the server settles on when it's declared" do
    extensions = list.flat_map { |type| type[:extensions] }
    expect(extensions).to eq(extensions.uniq)

    list.each do |type|
      type[:extensions].each do |extension|
        found = Marcel::MimeType.for(StringIO.new("\x01\x02\x03".b), name: "File.#{extension}", declared_type: type[:content_type])
        expect(found).to eq(type[:content_type]), "#{extension}: #{found}"
      end
    end
  end

  it "agrees with the asset" do
    tenant = create_tenant
    Dam.current_tenant = tenant
    { "Big.psb" => :psd, "Poster.psd" => :psd, "Flyer.pdf" => :pdf, "Logo.ai" => :pdf, "Logo.eps" => :eps, "Book.idml" => :idml,
      "Book.indd" => :indd, "Card.pxd" => :pixelmator, "Book.epub" => :epub, "Talk.key" => :iwork }.each do |name, contents|
      type = entry(name.split(".").last)
      asset = Dam::Asset.new(name: name, tenant: tenant, user: create_user(tenant))
      asset.file.attach(io: StringIO.new(DesignFiles.public_send(contents)), filename: name, content_type: type[:content_type])

      expect(asset).to be_valid, "#{name}: #{asset.errors.full_messages}"
      expect(asset).to have_attributes(content_type: type[:content_type], file_type: type[:file_type], editable_image?: type[:editable])
    end
  end
end
