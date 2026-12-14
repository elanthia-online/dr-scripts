# frozen_string_literal: true

# A model of the two hands, for specs of scripts that free a hand and take an
# item back later. GET, REMOVE and LIFT put the item in a free hand (the
# right one first) and fail when both hands are full, as the game does
# (lich-5 GET_ITEM_FAILURE_PATTERNS and LIFT_FAILURE_PATTERNS "You need a
# free hand"); LOWER, PUT and WEAR empty the hand holding the item and fail
# when no hand holds it. The hands are $left_hand and $right_hand, which the
# harness DRC.left_hand, DRC.right_hand, checkleft and checkright read, so a
# stubbed verb cannot report a success the game would refuse.
#
#   require_relative 'support/hand_model'
#   RSpec.describe Locksmithing do
#     include HandModel
#     before { model_hands(left: 'target shield', right: 'broadsword') }
#
module HandModel
  # Sets the hands and stubs DRCI.in_hands?, lower_item?, put_away_item?,
  # wear_item?, get_item?, remove_item? and lift? to follow them.
  #
  # @param left [String, nil] the item in the left hand
  # @param right [String, nil] the item in the right hand
  # @return [void]
  def model_hands(left:, right:)
    $left_hand = left
    $right_hand = right
    allow(DRCI).to receive(:in_hands?) { |item| !hand_holding(item).nil? }
    allow(DRCI).to receive(:lower_item?) { |item| empty_hand(item) }
    allow(DRCI).to receive(:put_away_item?) { |item, *| empty_hand(item) }
    allow(DRCI).to receive(:wear_item?) { |item| empty_hand(item) }
    allow(DRCI).to receive(:get_item?) { |item, *| fill_hand(item) }
    allow(DRCI).to receive(:remove_item?) { |item| fill_hand(item) }
    allow(DRCI).to receive(:lift?) { |item, *| fill_hand(item) }
  end

  # @return [Array<String, nil>] the left and right hands
  def hands
    [$left_hand, $right_hand]
  end

  private

  # The item's name without a leading ordinal ("first locksmith box").
  def hand_item_name(item)
    words = item.to_s.split
    words.shift if $ORDINALS.include?(words.first)
    words.join(' ')
  end

  def hand_holding(item)
    name = hand_item_name(item)
    if $right_hand == name
      :right
    elsif $left_hand == name
      :left
    end
  end

  def empty_hand(item)
    case hand_holding(item)
    when :right then $right_hand = nil
    when :left then $left_hand = nil
    else return false
    end
    true
  end

  def fill_hand(item)
    if $right_hand.nil?
      $right_hand = hand_item_name(item)
    elsif $left_hand.nil?
      $left_hand = hand_item_name(item)
    else
      return false
    end
    true
  end
end
