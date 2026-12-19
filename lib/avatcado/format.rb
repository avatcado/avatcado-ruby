# frozen_string_literal: true

module Avatcado
  # Pasted identifiers can contain narrow or nonbreaking spaces. Strip those
  # consistently before local checks and dispatch, without transliterating letters.
  module Identifier
    def self.text(input)
      return "" unless input.is_a?(String)
      return input if input.ascii_only?
      text = input.dup.force_encoding(Encoding::UTF_8)
      return "" unless text.valid_encoding?
      text = text.gsub(/[[:space:]\uFEFF]/, "")
      text.ascii_only? ? text : ""
    end
  end
  private_constant :Identifier

  # Local syntax checks only. Recognition never establishes registration.
  module Format
    EORI_COUNTRIES = %w[AT BE BG CY CZ DE DK EE ES FI FR GB GR HR HU IE IT LT LU LV MT NL PL PT RO SE SI SK XI].freeze

    def self.vat(input)
      number = normalize(input).sub(/(?:MWST|TVA|IVA|MVA)\z/, "").sub(/\A(?:CHE|LI)(?=\d)/, "CH").sub(/\AABN(?=\d)/, "AU")
      match = /\A([A-Z]{2})([A-Z0-9]+)\z/.match(number)
      return :malformed unless match
      country, id = match.captures
      pattern = case country
                when "AT" then /\AU\d{8}\z/
                when "BE" then /\A[01]\d{9}\z/
                when "BG" then /\A\d{9,10}\z/
                when "HR", "IT", "LV", "AU" then /\A\d{11}\z/
                when "CY" then /\A\d{8}[A-Z]\z/
                when "CZ" then /\A\d{8,10}\z/
                when "DK", "FI", "HU", "LU", "MT", "SI" then /\A\d{8}\z/
                when "EE", "DE", "EL", "PT", "CH", "NO" then /\A\d{9}\z/
                when "FR" then /\A[A-Z0-9]{2}\d{9}\z/
                when "IE" then /\A(?:\d{7}[A-Z]{1,2}|\d[A-Z]\d{5}[A-Z])\z/
                when "LT", "XI", "GB" then /\A\d{9}(?:\d{3})?\z/
                when "NL" then /\A\d{9}B\d{2}\z/
                when "PL", "SK" then /\A\d{10}\z/
                when "RO" then /\A\d{2,10}\z/
                when "ES" then /\A[A-Z0-9]\d{7}[A-Z0-9]\z/
                when "SE" then /\A\d{12}\z/
                else return :unsupported
                end
      return :malformed unless pattern.match?(id)
      checksum = case country
                 when "CH" then (weighted(id, [5, 4, 3, 2, 7, 6, 5, 4, 1]) % 11).zero?
                 when "NO" then (weighted(id, [3, 2, 7, 6, 5, 4, 3, 2, 1]) % 11).zero?
                 when "AU" then ((weighted(id, [10, 1, 3, 5, 7, 9, 11, 13, 15, 17, 19]) - 10) % 89).zero?
                 else true
                 end
      checksum ? :recognized : :malformed
    end

    def self.eori(input)
      number = normalize(input).sub(/\AEL(?=\d)/, "GR")
      match = /\A([A-Z]{2})([A-Z0-9]{1,15})\z/.match(number)
      return :malformed unless match
      country, id = match.captures
      return :unsupported unless EORI_COUNTRIES.include?(country)
      return :malformed if country == "GB" && !id.match?(/\A\d{12,15}\z/)
      :recognized
    end

    def self.normalize(input)
      Identifier.text(input).upcase.gsub(/[[:space:].-]/, "")
    end

    def self.weighted(number, weights)
      number.chars.zip(weights).sum { |digit, weight| digit.to_i * weight }
    end
    private_class_method :normalize, :weighted
  end
end
