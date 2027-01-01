require "rails_helper"

RSpec.describe Dam::DropZone do
  it "takes PDFs when it takes documents" do
    expect(described_class.new(accepted_file_types: nil).accepts_file_type?("pdf")).to be(true)
    expect(described_class.new(accepted_file_types: %w[document]).accepts_file_type?("pdf")).to be(true)
    expect(described_class.new(accepted_file_types: %w[image video audio]).accepts_file_type?("pdf")).to be(false)
    expect(described_class.new(accepted_file_types: %w[document]).accepts_file_type?("image")).to be(false)
  end
end
