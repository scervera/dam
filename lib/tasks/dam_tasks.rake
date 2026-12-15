namespace :dam do
  namespace :derivatives do
    desc "Remake the thumbnails and previews of transparent images (enqueues one job per candidate)"
    task transparent: :environment do
      ids = Dam::TransparentDerivativesJob.candidate_ids
      ids.each { |id| Dam::TransparentDerivativesJob.perform_later(id) }
      puts "Enqueued #{ids.size} image(s) to check for transparency."
    end
  end

  namespace :gps do
    desc "Re-read the GPS position of HEIC photos stored by 0.10.0 and earlier (DRY_RUN=1 only shows the changes)"
    task repair: :environment do
      dry_run = !ENV["DRY_RUN"].to_s.downcase.in?([ "", "0", "false", "no" ])
      result = Dam::GpsRepair.new(dry_run: dry_run).call
      puts "#{'Dry run, nothing saved. ' if dry_run}Checked #{result.checked} HEIC photo(s) with a position: " \
           "#{result.repaired} repaired, #{result.removed} removed (no usable position in the original), " \
           "#{result.unchanged} already right, #{result.failed} skipped (see above)."
    end
  end
end
