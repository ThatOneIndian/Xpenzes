import type { ComponentProps } from 'react';
import type { Ionicons } from '@expo/vector-icons';

type IconName = ComponentProps<typeof Ionicons>['name'];

export type Category = { id: string; label: string; icon: IconName; color: string };

// Categories a user can pick. 'settlement' is used internally for Settle Up payments.
export const CATEGORIES: Category[] = [
  { id: 'general', label: 'General', icon: 'receipt', color: '#7c9ef8' },
  { id: 'food', label: 'Food & Drink', icon: 'restaurant', color: '#FF9F0A' },
  { id: 'groceries', label: 'Groceries', icon: 'cart', color: '#34C759' },
  { id: 'transport', label: 'Transport', icon: 'car', color: '#5AC8FA' },
  { id: 'travel', label: 'Travel', icon: 'airplane', color: '#BF5AF2' },
  { id: 'rent', label: 'Rent', icon: 'home', color: '#FF6482' },
  { id: 'utilities', label: 'Utilities', icon: 'flash', color: '#FFD60A' },
  { id: 'entertainment', label: 'Fun', icon: 'film', color: '#FF453A' },
  { id: 'shopping', label: 'Shopping', icon: 'bag-handle', color: '#64D2FF' },
];

const SETTLEMENT: Category = { id: 'settlement', label: 'Settlement', icon: 'cash', color: '#34C759' };

export const getCategory = (id?: string | null): Category =>
  id === 'settlement' ? SETTLEMENT : CATEGORIES.find((c) => c.id === id) || CATEGORIES[0];

// Keyword guesses for auto-picking a category from a description or receipt merchant
const KEYWORDS: [string, RegExp][] = [
  ['groceries', /\b(grocer|supermarket|market|costco|walmart|target|trader joe|whole foods|aldi|kroger|safeway|lidl|tesco|sainsbury)/i],
  ['food', /\b(restaurant|cafe|coffee|starbucks|pizza|sushi|ramen|izakaya|burger|bar|pub|grill|diner|bistro|kitchen|taco|bbq|bakery|dinner|lunch|breakfast|brunch|drinks|food|mcdonald|chipotle)/i],
  ['transport', /\b(uber|lyft|taxi|cab|gas|fuel|shell|chevron|parking|toll|train|metro|subway|bus|transit)\b/i],
  ['travel', /\b(hotel|airbnb|hostel|flight|airline|airport|booking|expedia|trip|vacation)\b/i],
  ['rent', /\b(rent|lease|landlord|mortgage)\b/i],
  ['utilities', /\b(electric|power|water|internet|wifi|utility|utilities|phone bill|gas bill|comcast|verizon|at&t)\b/i],
  ['entertainment', /\b(movie|cinema|concert|ticket|netflix|spotify|game|bowling|karaoke|museum|show)\b/i],
  ['shopping', /\b(amazon|mall|store|shop|clothing|ikea|best buy|apple store)\b/i],
];

export const guessCategory = (text?: string | null): string | null => {
  if (!text) return null;
  const match = KEYWORDS.find(([, re]) => re.test(text));
  return match ? match[0] : null;
};
