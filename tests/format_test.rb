# frozen_string_literal: true

require_relative "test_helper"

class FormatTest < Minitest::Test
  def test_vat_and_gst_are_local_syntax_checks
    ["DE000000000", "nl-111.111.111-b01", "FRAB123456789", "ABN 51 824 753 556",
     "CHE-222.222.225 TVA", "LI222222225", "IE1A12345A", "NO974760819MVA"].each do |number|
      assert_equal :recognized, Avatcado::Format.vat(number), number
    end
    ["DE123", "NL111111111", "AU51824753555", "CHE222222224", "NO974760818", "GB!", nil].each do |number|
      assert_equal :malformed, Avatcado::Format.vat(number)
    end
    assert_equal :unsupported, Avatcado::Format.vat("ZZ111111111")
  end

  def test_eori_is_distinct_from_vat
    ["NL111111111", "GB111111111111", "XIABC", "EL123", "GR123"].each do |number|
      assert_equal :recognized, Avatcado::Format.eori(number)
    end
    assert_equal :malformed, Avatcado::Format.eori("GB123")
    assert_equal :malformed, Avatcado::Format.eori(nil)
    assert_equal :unsupported, Avatcado::Format.eori("AU51824753556")
  end
end
