require "rails_helper"

RSpec.describe Dam::PdfPreviewJob do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }

  def asset(filename, bytes = DesignFiles.pdf)
    Dam.current_tenant = tenant
    Dam::Asset.new(name: filename, tenant: tenant, user: user).tap do |asset|
      asset.file.attach(io: StringIO.new(bytes), filename: filename)
      asset.save!
    end
  ensure
    Dam.current_tenant = nil
  end

  it "makes the preview of a new PDF, ahead of the PDFs already in the library" do
    asset("Flyer.pdf")
    job = enqueued_jobs.find { |enqueued| enqueued["job_class"] == described_class.name }
    expect(job["priority"]).to eq(described_class::NEW_UPLOAD_PRIORITY)
    expect(Dam::ThumbnailGenerationJob).not_to have_been_enqueued
    expect(described_class::NEW_UPLOAD_PRIORITY).to be < described_class::BACKLOG_PRIORITY

    perform_enqueued_jobs(only: described_class)
    expect(Dam::Asset.last.thumbnail).to be_attached
    expect(Dam::Asset.last.preview).to be_attached
    expect(Dam.current_tenant).to be_nil
  end

  it "makes those of every PDF without a thumbnail, newest first and after other work" do
    older, newer, done = asset("Older.pdf"), asset("Newer.pdf"), asset("Done.pdf")
    logo = asset("Logo.ai")
    done.generate_thumbnail
    thumbnail = done.thumbnail.blob
    clear_enqueued_jobs

    expect(described_class.candidate_ids).to eq([ newer.id, older.id ])

    described_class.perform_now
    expect(enqueued_jobs.map { |job| [ job["arguments"], job["priority"] ] })
      .to eq([ newer, older ].map { |pdf| [ [ pdf.id ], described_class::BACKLOG_PRIORITY ] })

    perform_enqueued_jobs(only: described_class)
    expect([ older, newer ].map { |pdf| pdf.reload.thumbnail.attached? }).to eq([ true, true ])
    expect(logo.reload.thumbnail).not_to be_attached
    expect(done.reload.thumbnail.blob).to eq(thumbnail)
    expect(described_class.candidate_ids).to be_empty
  end

  it "leaves a PDF that can't be drawn, one that has its preview, and a deleted asset alone" do
    damaged = asset("Damaged.pdf", "%PDF-1.4\nnot really")
    expect { described_class.perform_now(damaged.id) }.not_to raise_error
    expect(damaged.reload.thumbnail).not_to be_attached

    done = asset("Done.pdf").tap(&:generate_thumbnail)
    expect(Dam::DesignFile).not_to receive(:picture_of)
    described_class.perform_now(done.id)
    described_class.perform_now(0)
  end

  it "draws at the lowest CPU priority, with one thread and more time" do
    pdf = asset("Flyer.pdf")
    environment = nil
    allow(Process).to receive(:spawn).and_wrap_original do |original, env, *rest, **options|
      environment = env
      original.call(env, *rest, **options)
    end

    described_class.perform_now(pdf.id)
    expect(environment).to include("DAM_RENDER_NICE" => "19", "VIPS_CONCURRENCY" => "1")
    expect(pdf.reload.preview).to be_attached

    asset("Logo.ai").generate_thumbnail
    expect(environment.keys).not_to include("DAM_RENDER_NICE", "VIPS_CONCURRENCY")
  end
end
