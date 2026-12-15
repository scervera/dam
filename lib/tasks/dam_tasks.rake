namespace :dam do
  namespace :derivatives do
    desc "Remake the thumbnails and previews of transparent images (enqueues one job per candidate)"
    task transparent: :environment do
      ids = Dam::TransparentDerivativesJob.candidate_ids
      ids.each { |id| Dam::TransparentDerivativesJob.perform_later(id) }
      puts "Enqueued #{ids.size} image(s) to check for transparency."
    end
  end

  namespace :heic do
    desc "Re-read the GPS position and dates of stored HEIC photos (DRY_RUN=1 only shows the changes)"
    task repair: :environment do
      dry_run = !ENV["DRY_RUN"].to_s.downcase.in?([ "", "0", "false", "no" ])
      result = Dam::HeicRepair.new(dry_run: dry_run).call
      puts "#{'Dry run, nothing saved. ' if dry_run}Checked #{result.checked} HEIC photo(s): #{result.repaired} repaired, " \
           "#{result.unchanged} already right, #{result.failed} skipped (see above)."
    end
  end
end
