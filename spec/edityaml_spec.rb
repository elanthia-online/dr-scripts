# frozen_string_literal: true

require_relative 'spec_helper'

# Load the SetupConfig class (the trailing SetupConfig.new is not executed;
# load_lic_class extracts only the class body).
load_lic_class('edityaml.lic', 'SetupConfig')

RSpec.describe SetupConfig do
  # A bare instance holding the gear list the gear menus read, rather than
  # running #initialize (which prints the banner and waits for ;send input).
  def build(gear)
    instance = SetupConfig.allocate
    instance.instance_variable_set(:@line_length, 80)
    instance.instance_variable_set(:@user_settings, OpenStruct.new(gear: gear))
    instance.instance_variable_set(:@gearlist, gear)
    instance
  end

  # Answers the menu's ;send prompts in order, and keeps the menu the item
  # menu returns to from waiting for input of its own.
  def answer(instance, *choices)
    allow(instance).to receive(:wait_for_response).and_return(*choices)
    allow(instance).to receive(:display_gear_setup_menu)
  end

  let(:shield) { { adjective: 'target', name: 'shield', is_leather: true, is_worn: true } }

  # Every repairer repairs every item, so the item menu no longer shows or
  # toggles is_leather.
  describe '#display_item_creation_menu' do
    it 'does not show Leather or Metallic for the item being edited' do
      instance = build([shield])
      answer(instance, 8)
      instance.display_item_creation_menu(shield.dup)
      expect(displayed_messages).to include('Editing: target shield Wearable')
      expect(displayed_messages.join("\n")).not_to match(/Leather|Metallic/)
    end

    it 'offers no is_leather toggle and keeps every other option on its number' do
      instance = build([shield])
      answer(instance, 8)
      instance.display_item_creation_menu(shield.dup)
      expect(displayed_messages).to include(
        '1. Set Adjective/Name', '3. Toggle Worn', '4. Toggle Hinders Locksmithing',
        '5. Set tie_to (hold tie item in left hand, or empty to clear)', '6. Toggle Swappable weapon',
        '7. Save item', '8. Discard changes', '9. Remove item'
      )
      expect(displayed_messages.grep(/^2\./)).to be_empty
    end

    it 'treats 2 as an invalid choice and leaves is_leather alone' do
      instance = build([shield])
      answer(instance, 2, 7)
      instance.display_item_creation_menu(shield.dup)
      expect(displayed_messages).to include('Invalid Selection')
      expect(instance.instance_variable_get(:@user_settings).gear).to eq([shield])
    end

    it 'saves an edited item with its existing is_leather key untouched' do
      instance = build([shield])
      answer(instance, 3, 7)
      instance.display_item_creation_menu(shield.dup)
      expect(instance.instance_variable_get(:@user_settings).gear)
        .to eq([{ adjective: 'target', name: 'shield', is_leather: true, is_worn: false }])
    end

    it 'saves a new item without an is_leather key' do
      gloves = { adjective: 'leather', name: 'gloves' }
      instance = build([])
      answer(instance, 3, 7)
      instance.display_item_creation_menu(gloves)
      expect(instance.instance_variable_get(:@user_settings).gear)
        .to eq([{ adjective: 'leather', name: 'gloves', is_worn: true }])
    end
  end

  describe '#display_gear_setup_menu' do
    it 'lists gear without leather or metallic' do
      instance = build([shield, { adjective: 'steel', name: 'sword' }])
      allow(instance).to receive(:wait_for_response).and_return(4)
      allow(instance).to receive(:display_main_menu)
      instance.display_gear_setup_menu
      expect(displayed_messages).to include('2. Edit: target shield wearable', '3. Edit: steel sword', '4. Return to previous menu')
      expect(displayed_messages.join("\n")).not_to match(/leather|metallic/i)
    end
  end
end
