# frozen_string_literal: true

module Dam
  module Ai
    class AutoTaggingService
      TAG_NAME_FORMAT = /\A[a-zA-Z0-9\s\-_]+\z/
      # The JSON the model must return.
      TAG_SCHEMA = {
        type: "object",
        properties: {
          existing_tags: { type: "array", items: { type: "string" } },
          new_tags: { type: "array", items: { type: "string" } }
        },
        required: %w[existing_tags new_tags],
        additionalProperties: false
      }.freeze
      MIN_TAG_LENGTH = 2
      MAX_TAG_LENGTH = 50

      attr_reader :asset

      def initialize(asset:)
        @asset = asset
      end

      def call
        return false unless Dam.ai_tagging_enabled?
        return false unless asset.image?
        return false unless asset.file.attached?

        image = image_for_tagging
        return false if image.nil?

        existing_tag_names = tenant_tag_names
        result = provider.analyze_image(
          prompt: build_prompt(existing_tag_names),
          image_bytes: image[:bytes],
          mime: image[:mime],
          schema: TAG_SCHEMA,
          max_tokens: 512
        )

        tag_names = validate_tags(result.data, existing_tag_names)
        return false if tag_names.empty?

        apply_tags(tag_names)
        asset.update_columns(ai_auto_tagged_at: Time.current, ai_tagging_error: nil)
        true
      rescue Dam::Ai::Providers::Base::RefusalError, Dam::Ai::Providers::Base::UnsupportedInputError => e
        # Retrying the same image won't change the outcome: record it and stop.
        Rails.logger.warn "Dam::Ai::AutoTaggingService skipped asset #{asset.id}: #{e.message}"
        asset.update_columns(ai_tagging_error: e.message.truncate(500))
        false
      rescue StandardError => e
        Rails.logger.error "Dam::Ai::AutoTaggingService failed for asset #{asset.id}: #{e.message}"
        Rails.logger.error e.backtrace.first(10).join("\n")
        asset.update_columns(ai_tagging_error: e.message.truncate(500))
        raise
      end

      private

      def provider
        @provider ||= Dam::Ai::Providers.current
      end

      def max_tags
        ENV.fetch("DAM_AI_AUTO_TAG_MAX_TAGS", "10").to_i.clamp(1, 20)
      end

      def tenant_tag_names
        Dam::Tag.where(tenant_id: asset.tenant_id).pluck(:name)
      end

      # The preview (a 1920px JPEG) when there is one, otherwise the original file (never a
      # design file, which no provider reads).
      def image_for_tagging
        return nil if asset.design_file? && !asset.preview.attached?

        attachment = asset.preview.attached? ? asset.preview : asset.file
        return nil unless attachment&.attached?

        blob = attachment.blob
        { bytes: blob.download, mime: blob.content_type.presence || "image/jpeg" }
      end

      def build_prompt(existing_tag_names)
        existing_list = existing_tag_names.any? ? existing_tag_names.join(", ") : "(none yet)"
        <<~PROMPT
          Analyze this image and suggest tags for a digital asset library.

          Existing tags for this library (prefer these when they apply): #{existing_list}

          Return a JSON object with exactly two arrays of strings:
          - "existing_tags": tags from the list above that apply to this image (use the exact names).
          - "new_tags": short descriptive tags not in the list (e.g. subject, style, setting). Use lowercase, 2-50 characters, only letters, numbers, spaces, hyphens, underscores.

          Limit total tags to #{max_tags}. Return only the JSON object.
        PROMPT
      end

      def validate_tags(data, existing_tag_names)
        existing = Array(data["existing_tags"]).map { |s| s.to_s.strip }.reject(&:blank?)
        new_tags = Array(data["new_tags"]).map { |s| sanitize_tag_name(s.to_s) }.reject(&:blank?)

        combined = (existing + new_tags).uniq { |name| Dam::Tag.lookup_key(name) }
        known = existing_tag_names.map { |name| Dam::Tag.lookup_key(name) }
        combined = combined.select { |name| known.include?(Dam::Tag.lookup_key(name)) || valid_tag_name?(name) }
        combined.first(max_tags)
      end

      def sanitize_tag_name(raw)
        return nil if raw.blank?
        s = raw.strip
        s = s.gsub(/[^a-zA-Z0-9\s\-_]/, "").strip
        s = s[0, MAX_TAG_LENGTH] if s.length > MAX_TAG_LENGTH
        s.length >= MIN_TAG_LENGTH ? s : nil
      end

      def valid_tag_name?(name)
        return false if name.length < MIN_TAG_LENGTH || name.length > MAX_TAG_LENGTH
        name.match?(TAG_NAME_FORMAT)
      end

      def apply_tags(tag_names)
        tag_names.each { |name| asset.add_tag(name) }
      end
    end
  end
end
